import 'dart:async';

import 'package:oidc_core/oidc_core.dart';

/// Runs interactive browser flows one at a time on a platform that has a
/// single authentication browser (an Android Custom Tab or Auth Tab, an iOS or
/// macOS `ASWebAuthenticationSession`).
///
/// Every flow has an owner, normally the
/// [OidcUserManagerBase.interactionOwnerId] the manager sends in its
/// [OidcInteractiveFlowContext]. A flow without an owner belongs to one shared
/// anonymous owner. The rules:
///
/// * A new flow of the owner whose flow is running or waiting replaces that
///   flow. The old call returns `null`; the new flow starts when the old
///   native call has ended, or takes the old one's place in the queue.
/// * A flow of a different owner waits its turn, first in first out
///   ([OidcInteractiveFlowMode.queue]), for at most `maxWait` when one is
///   given. [OidcInteractiveFlowMode.reject] fails it at once instead, and
///   [OidcInteractiveFlowMode.supersede] ends the running flow (whose call then
///   throws [OidcInteractionSupersededException]) and goes next.
/// * A `prompt=none` flow (`isSilent`) never waits and never interrupts: while
///   the browser is busy it fails at once with
///   [OidcInteractionInProgressException].
/// * At most one `start` call is in flight at any time. The next flow starts
///   only after the previous native call has completed, so a native plugin
///   that replaces its in-flight session (newest wins) never sees a second
///   call from here.
///
/// A flow that had to wait runs [beforeQueuedStart] first. Android uses it to
/// wait until the app is in the foreground again, so the host-resume check of
/// the previous flow cannot end the next one.
///
/// The coordinator is pure Dart and has no idea how a flow is shown: `start`
/// performs the native call and `cancelNative` closes it.
class OidcInteractiveFlowCoordinator {
  ///
  OidcInteractiveFlowCoordinator({this.beforeQueuedStart});

  /// Awaited before a flow that waited in the queue starts. `null` starts it
  /// at once.
  final Future<void> Function()? beforeQueuedStart;

  /// How many native flow ids [ownerOfNativeFlow] remembers.
  static const int _maxRememberedFlowIds = 64;

  _Flow? _current;
  final _queue = <_Flow>[];
  // Insertion-ordered (a map literal is a LinkedHashMap), oldest first.
  final _ownerByNativeFlowId = <String, String?>{};

  /// Whether a flow is running or waiting.
  bool get isBusy => _current != null || _queue.isNotEmpty;

  /// The owner of the running flow, or `null` when there is none (or it is
  /// anonymous).
  String? get runningOwnerId => _current?.ownerId;

  /// Runs [start] when the browser is free, following the rules in the class
  /// documentation, and returns its result.
  ///
  /// Returns `null` when the flow was replaced by a newer flow of the same
  /// owner or cancelled through [cancelOwner] or [cancelAll], whatever the
  /// native call returned. Throws [OidcInteractionInProgressException] when
  /// the flow could not get the browser, [OidcInteractionSupersededException]
  /// when another owner took it over, and whatever [start] throws.
  ///
  /// [cancelNative] must end the native call [start] made (the host
  /// `cancel()`), so that its Future completes.
  Future<T?> run<T>({
    required String? ownerId,
    required Future<T?> Function() start,
    required Future<void> Function() cancelNative,
    OidcInteractiveFlowMode mode = OidcInteractiveFlowMode.queue,
    Duration? maxWait,
    bool isSilent = false,
  }) {
    final flow = _Flow(
      ownerId: ownerId,
      start: start,
      cancelNative: cancelNative,
    );

    if (isSilent) {
      final blocker = _current ?? _queue.firstOrNull;
      if (blocker != null) {
        return Future.error(
          OidcInteractionInProgressException(
            message:
                'A prompt=none request does not wait for, or interrupt, an '
                'interactive browser flow that is already in progress.',
            blockingOwnerId: blocker.ownerId,
          ),
        );
      }
      _begin(flow, waited: false);
      return flow.result<T>();
    }

    // The same owner replaces its own waiting flow, in place.
    final ownQueued = _queue.indexWhere((f) => f.ownerId == ownerId);
    if (ownQueued != -1) {
      final old = _queue[ownQueued];
      _queue[ownQueued] = flow;
      old.end(const _Outcome.nothing());
      _armMaxWait(flow, mode == OidcInteractiveFlowMode.queue ? maxWait : null);
      return flow.result<T>();
    }

    final current = _current;
    if (current == null) {
      _begin(flow, waited: false);
      return flow.result<T>();
    }

    // The same owner replaces its own running flow and goes next.
    if (current.ownerId == ownerId) {
      _queue.insert(0, flow);
      unawaited(_endCurrent(current, const _Outcome.nothing()));
      return flow.result<T>();
    }

    switch (mode) {
      case OidcInteractiveFlowMode.reject:
        return Future.error(
          OidcInteractionInProgressException(
            message: 'Another interactive browser flow is in progress and this '
                'manager is set to reject instead of waiting.',
            blockingOwnerId: current.ownerId,
          ),
        );
      case OidcInteractiveFlowMode.supersede:
        _queue.insert(0, flow);
        unawaited(_endCurrent(current, _Outcome.superseded(ownerId)));
        return flow.result<T>();
      case OidcInteractiveFlowMode.queue:
        _queue.add(flow);
        _armMaxWait(flow, maxWait);
        return flow.result<T>();
    }
  }

  /// Cancels the running and waiting flows of [ownerId] (`null` is the
  /// anonymous owner). Their calls return `null`.
  Future<void> cancelOwner(String? ownerId) async {
    for (final f in _queue.where((f) => f.ownerId == ownerId).toList()) {
      _queue.remove(f);
      f.end(const _Outcome.nothing());
    }
    final current = _current;
    if (current != null && current.ownerId == ownerId) {
      await _endCurrent(current, const _Outcome.nothing());
    }
  }

  /// Cancels every running and waiting flow. Their calls return `null`.
  Future<void> cancelAll() async {
    for (final f in _queue.toList()) {
      _queue.remove(f);
      f.end(const _Outcome.nothing());
    }
    final current = _current;
    if (current != null) {
      await _endCurrent(current, const _Outcome.nothing());
    }
  }

  /// The owner of the flow a native event with [nativeFlowId] belongs to.
  ///
  /// The native plugins number their flows themselves. Because only one
  /// native call is in flight at a time, a flow id seen for the first time
  /// while a call is in flight belongs to that call's owner; the pairing is
  /// remembered so events that arrive after the call ended are still
  /// attributed. Returns `null` for an unknown id, an anonymous flow, or a
  /// `null` id.
  String? ownerOfNativeFlow(String? nativeFlowId) {
    if (nativeFlowId == null) return null;
    if (_ownerByNativeFlowId.containsKey(nativeFlowId)) {
      return _ownerByNativeFlowId[nativeFlowId];
    }
    final current = _current;
    if (current == null || !current.nativeStarted) return null;
    _ownerByNativeFlowId[nativeFlowId] = current.ownerId;
    while (_ownerByNativeFlowId.length > _maxRememberedFlowIds) {
      _ownerByNativeFlowId.remove(_ownerByNativeFlowId.keys.first);
    }
    return current.ownerId;
  }

  void _armMaxWait(_Flow flow, Duration? maxWait) {
    if (maxWait == null) return;
    flow.maxWaitTimer = Timer(maxWait, () {
      if (!_queue.remove(flow)) return;
      flow.end(
        _Outcome.error(
          OidcInteractionInProgressException(
            message:
                'Waited $maxWait for another interactive browser flow to end.',
            blockingOwnerId: _current?.ownerId,
          ),
          StackTrace.current,
        ),
      );
    });
  }

  /// Makes [flow] the current one and starts it, after [beforeQueuedStart]
  /// when it [waited].
  void _begin(_Flow flow, {required bool waited}) {
    flow.maxWaitTimer?.cancel();
    _current = flow;
    unawaited(_drive(flow, waited: waited));
  }

  Future<void> _drive(_Flow flow, {required bool waited}) async {
    final gate = beforeQueuedStart;
    if (waited && gate != null) {
      try {
        await gate();
      } on Object {
        // A failing gate must not wedge the queue; start anyway.
      }
      if (flow.ended) {
        // Cancelled or replaced while waiting for the gate: no native call.
        _finishCurrent(flow);
        return;
      }
    }
    flow.nativeStarted = true;
    _Outcome outcome;
    try {
      outcome = _Outcome.value(await flow.start());
    } on Object catch (e, st) {
      outcome = _Outcome.error(e, st);
    }
    // A cancelled or replaced flow already has its outcome; this is ignored.
    flow.end(outcome);
    _finishCurrent(flow);
  }

  void _finishCurrent(_Flow flow) {
    if (!identical(_current, flow)) return;
    _current = null;
    if (_queue.isNotEmpty) {
      _begin(_queue.removeAt(0), waited: true);
    }
  }

  /// Ends the current [flow] with [outcome] and closes its native call. The
  /// next flow starts once that call has returned (see [_drive]).
  Future<void> _endCurrent(_Flow flow, _Outcome outcome) async {
    final alreadyEnded = flow.ended;
    flow.end(outcome);
    if (alreadyEnded || !flow.nativeStarted) return;
    try {
      await flow.cancelNative();
    } on Object {
      // The native call still completes on its own (redirect, close, timeout).
    }
  }
}

final class _Outcome {
  const _Outcome.nothing()
      : value = null,
        error = null,
        stackTrace = null;
  const _Outcome.value(this.value)
      : error = null,
        stackTrace = null;
  const _Outcome.error(Object this.error, this.stackTrace) : value = null;
  _Outcome.superseded(String? byOwnerId)
      : value = null,
        error = OidcInteractionSupersededException(
          supersedingOwnerId: byOwnerId,
        ),
        stackTrace = StackTrace.current;

  final Object? value;
  final Object? error;
  final StackTrace? stackTrace;
}

final class _Flow {
  _Flow({
    required this.ownerId,
    required this.start,
    required this.cancelNative,
  });

  final String? ownerId;
  final Future<Object?> Function() start;
  final Future<void> Function() cancelNative;
  final _completer = Completer<Object?>();
  Timer? maxWaitTimer;

  /// Whether `start` has been called.
  bool nativeStarted = false;

  bool get ended => _completer.isCompleted;

  /// Settles the caller's Future once; later outcomes are ignored.
  void end(_Outcome outcome) {
    maxWaitTimer?.cancel();
    if (_completer.isCompleted) return;
    final error = outcome.error;
    if (error != null) {
      _completer.completeError(error, outcome.stackTrace);
    } else {
      _completer.complete(outcome.value);
    }
  }

  Future<T?> result<T>() => _completer.future.then((v) => v as T?);
}
