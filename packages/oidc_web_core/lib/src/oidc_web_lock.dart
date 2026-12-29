import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:web/web.dart';

final _logger = Logger('Oidc.OidcWebLock');

/// A lock of the browser that all tabs of this origin share, from
/// [Web Locks](https://developer.mozilla.org/en-US/docs/Web/API/Web_Locks_API).
///
/// The browser releases it when the page that holds it is closed or left.
class OidcWebLock {
  OidcWebLock._(LockManager locks, String name, LockOptions options) {
    // It may fail before anybody waits for it.
    _answered.future.ignore();

    JSPromise<JSAny?> onAnswer(Lock? lock) {
      final isHeld = lock != null;
      if (isHeld) {
        _heldHere[name] = this;
      }
      _answered.complete(isHeld);
      return (isHeld ? _released.future : Future<void>.value()).toJS;
    }

    // `request` ends when the lock is given back, and fails when there is none
    // or when another tab took it. So nothing waits for it but this.
    unawaited(
      Future.sync(() => locks.request(name, options, onAnswer.toJS).toDart)
          .then(
            (_) {},
            onError: (Object error, StackTrace stackTrace) {
              if (_answered.isCompleted) {
                _isLost = true;
              } else {
                _answered.completeError(error, stackTrace);
              }
            },
          )
          .whenComplete(() {
            if (identical(_heldHere[name], this)) {
              _heldHere.remove(name);
            }
          }),
    );
  }

  /// The locks this page holds, by name.
  static final _heldHere = <String, OidcWebLock>{};

  final _answered = Completer<bool>();
  final _released = Completer<void>();
  bool _isLost = false;
  bool _wasTakenOver = false;

  /// Whether no other tab has had the lock since this one got it, or could still
  /// be at work with it from before.
  bool get isExclusive => !_isLost && !_wasTakenOver;

  /// Gives the lock back.
  void release() {
    if (!_released.isCompleted) {
      _released.complete();
    }
  }

  /// Waits for the lock [name] and returns it, or null when the browser has no
  /// such locks here: they need a secure context, and an origin that may store
  /// something.
  ///
  /// When one page has held it for [takeOverAfter], this page takes it over.
  static Future<OidcWebLock?> wait(
    String name, {
    required Duration takeOverAfter,
  }) async {
    final locks = _locks;
    if (locks == null) {
      return null;
    }
    final abort = AbortController();
    final own = OidcWebLock._(locks, name, LockOptions(signal: abort.signal));
    // It may be granted just before, so it is given back as well.
    void stopWaiting() {
      abort.abort();
      own.release();
    }

    try {
      var holder = await _holder(locks, name);
      while (true) {
        final isHeld = await OidcInternalUtilities.waitAtMost<bool?>(
          takeOverAfter,
          own._answered.future,
          onTimeout: () => null,
        );
        if (isHeld != null) {
          // If this page hung when it got the lock, somebody may have taken it
          // over already. The browser has said so once it answers this.
          await _holder(locks, name, askBrowser: true);
          return own._isLost
              ? await wait(name, takeOverAfter: takeOverAfter)
              : own;
        }
        // Several pages may have had their turn since. This one keeps its place
        // in the queue and only acts if a single page had it all that time.
        final holderNow = await _holder(locks, name);
        if (holderNow != null && holderNow == holder) {
          if (await _takeOver(locks, name, holder: holderNow) case final it?) {
            _logger.warning(
              'Another tab started to refresh or to save the session and has not '
              'finished in ${takeOverAfter.inSeconds} seconds, so this tab takes '
              'over.',
            );
            stopWaiting();
            return it;
          }
        }
        holder = holderNow;
      }
    } on Object catch (error) {
      stopWaiting();
      _logger.warning(
        'The browser gave no lock, so another tab could refresh or save the '
        'session at the same time.',
        error,
      );
      return null;
    }
  }

  /// Takes the lock [name] from [holder], or returns null when somebody else does
  /// that already or [holder] has given it back.
  ///
  /// Only one may do it at a time. Otherwise each of those waiting would take it
  /// from the one before, which had only just begun.
  static Future<OidcWebLock?> _takeOver(
    LockManager locks,
    String name, {
    required Object holder,
  }) async {
    final right = OidcWebLock._(
      locks,
      '$name.takeover',
      LockOptions(ifAvailable: true),
    );
    try {
      if (!await right._answered.future ||
          await _holder(locks, name) != holder) {
        return null;
      }
      final taken = OidcWebLock._(locks, name, LockOptions(steal: true))
        .._wasTakenOver = true;
      await taken._answered.future;
      return taken;
    } finally {
      right.release();
    }
  }

  /// Who holds the lock [name], as something to compare with, or null when
  /// nobody does or the browser doesn't say.
  ///
  /// The browser only knows the page. Two managers of this page can still be
  /// told apart.
  static Future<Object?> _holder(
    LockManager locks,
    String name, {
    bool askBrowser = false,
  }) async {
    if (_heldHere[name] case final own? when !askBrowser) {
      return own;
    }
    try {
      final snapshot = await locks.query().toDart;
      for (final lock in snapshot.held.toDart) {
        if (lock.name == name) {
          return lock.clientId;
        }
      }
    } on Object catch (error) {
      _logger.fine('Asking for the holder of a lock failed.', error);
    }
    return null;
  }

  /// Null outside a secure context and in older browsers.
  static LockManager? get _locks => globalContext
      .getProperty<JSObject?>('navigator'.toJS)
      ?.getProperty<LockManager?>('locks'.toJS);
}
