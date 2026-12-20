import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

/// A fake native browser: every started flow stays open until the test
/// resolves it, and [cancel] resolves the open one with `null` the way the
/// host `cancel()` does (`USER_CANCELLED`, mapped to `null`).
class _Native {
  final open = <String, Completer<String?>>{};
  final started = <String>[];
  int inFlight = 0;
  int maxInFlight = 0;
  int cancelCalls = 0;

  Future<String?> Function() start(String name) => () {
        started.add(name);
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        final c = Completer<String?>();
        open[name] = c;
        return c.future.whenComplete(() => inFlight--);
      };

  Future<void> cancel() async {
    cancelCalls++;
    for (final c in open.values) {
      if (!c.isCompleted) c.complete(null);
    }
  }

  void finish(String name, [String? value]) =>
      open[name]!.complete(value ?? 'redirect:$name');

  void fail(String name, Object error) => open[name]!.completeError(error);
}

Future<void> _settle() => pumpEventQueue();

void main() {
  late _Native native;
  late OidcInteractiveFlowCoordinator coordinator;

  setUp(() {
    native = _Native();
    coordinator = OidcInteractiveFlowCoordinator();
  });

  Future<String?> run(
    String owner,
    String name, {
    OidcInteractiveFlowMode mode = OidcInteractiveFlowMode.queue,
    Duration? maxWait,
    bool isSilent = false,
  }) =>
      coordinator.run<String>(
        ownerId: owner,
        mode: mode,
        maxWait: maxWait,
        isSilent: isSilent,
        start: native.start(name),
        cancelNative: native.cancel,
      );

  test('an idle coordinator starts a flow at once', () async {
    final a = run('A', 'a1');
    await _settle();
    expect(native.started, ['a1']);
    native.finish('a1');
    expect(await a, 'redirect:a1');
    expect(coordinator.isBusy, isFalse);
  });

  test(
      'flows of different owners run one after another, first in first out, '
      'and never more than one native call is in flight', () async {
    final a = run('A', 'a1');
    final b = run('B', 'b1');
    final c = run('C', 'c1');
    await _settle();
    expect(native.started, ['a1'], reason: 'B and C wait');

    native.finish('a1');
    expect(await a, 'redirect:a1', reason: 'A is not cancelled by B');
    await _settle();
    expect(native.started, ['a1', 'b1']);

    native.finish('b1');
    expect(await b, 'redirect:b1');
    await _settle();
    native.finish('c1');
    expect(await c, 'redirect:c1');

    expect(native.started, ['a1', 'b1', 'c1']);
    expect(native.maxInFlight, 1);
    expect(native.cancelCalls, 0);
  });

  test('an error of one flow reaches only its caller and the queue moves on',
      () async {
    final a = run('A', 'a1');
    final b = run('B', 'b1');
    await _settle();
    native.fail('a1', const OidcException('boom'));
    await expectLater(a, throwsA(isA<OidcException>()));
    await _settle();
    native.finish('b1');
    expect(await b, 'redirect:b1');
  });

  test(
      'the same owner supersedes its own running flow: the old call returns '
      'null and the new one starts once the old native call has ended',
      () async {
    final first = run('A', 'a1');
    await _settle();
    final second = run('A', 'a2');
    await _settle();

    expect(native.cancelCalls, 1);
    expect(await first, isNull);
    await _settle();
    expect(native.started, ['a1', 'a2']);
    native.finish('a2');
    expect(await second, 'redirect:a2');
    expect(native.maxInFlight, 1);
  });

  test('the same owner replaces its own queued flow and keeps its place',
      () async {
    final a = run('A', 'a1');
    final b1 = run('B', 'b1');
    final c = run('C', 'c1');
    final b2 = run('B', 'b2');
    expect(await b1, isNull);

    native.finish('a1');
    await a;
    await _settle();
    expect(native.started, ['a1', 'b2'], reason: 'b2 took b1 place before C');
    native.finish('b2');
    expect(await b2, 'redirect:b2');
    await _settle();
    native.finish('c1');
    expect(await c, 'redirect:c1');
  });

  test(
      'a prompt=none flow never waits: it fails at once while another flow '
      'holds the browser, naming its owner', () async {
    final a = run('A', 'a1');
    await _settle();
    await expectLater(
      run('B', 'silent', isSilent: true),
      throwsA(
        isA<OidcInteractionInProgressException>()
            .having((e) => e.blockingOwnerId, 'blockingOwnerId', 'A')
            .having((e) => e.code, 'code', 'interaction_in_progress'),
      ),
    );
    await expectLater(
      run('A', 'silent', isSilent: true),
      throwsA(isA<OidcInteractionInProgressException>()),
      reason: 'it does not pre-empt its own owner either',
    );
    expect(native.started, ['a1']);
    expect(native.cancelCalls, 0);
    native.finish('a1');
    expect(await a, 'redirect:a1');
  });

  test('a prompt=none flow runs when the browser is free', () async {
    final s = run('B', 'silent', isSilent: true);
    await _settle();
    native.finish('silent');
    expect(await s, 'redirect:silent');
  });

  test('a flow arriving while a prompt=none flow runs waits for it', () async {
    final s = run('B', 'silent', isSilent: true);
    final a = run('A', 'a1');
    await _settle();
    expect(native.started, ['silent']);
    native.finish('silent');
    await s;
    await _settle();
    native.finish('a1');
    expect(await a, 'redirect:a1');
  });

  test('reject mode fails at once when another owner holds the browser',
      () async {
    final a = run('A', 'a1');
    await expectLater(
      run('B', 'b1', mode: OidcInteractiveFlowMode.reject),
      throwsA(
        isA<OidcInteractionInProgressException>().having(
          (e) => e.blockingOwnerId,
          'blockingOwnerId',
          'A',
        ),
      ),
    );
    await _settle();
    native.finish('a1');
    expect(await a, 'redirect:a1');
    expect(native.started, ['a1']);
  });

  test('reject mode still replaces the same owner flow', () async {
    final first = run('A', 'a1', mode: OidcInteractiveFlowMode.reject);
    await _settle();
    final second = run('A', 'a2', mode: OidcInteractiveFlowMode.reject);
    expect(await first, isNull);
    await _settle();
    native.finish('a2');
    expect(await second, 'redirect:a2');
  });

  test(
      'supersede mode ends the other owner flow with a typed error and takes '
      'over the browser', () async {
    final a = run('A', 'a1');
    final c = run('C', 'c1');
    await _settle();
    final b = run('B', 'b1', mode: OidcInteractiveFlowMode.supersede);

    await expectLater(
      a,
      throwsA(
        isA<OidcInteractionSupersededException>().having(
          (e) => e.supersedingOwnerId,
          'supersedingOwnerId',
          'B',
        ),
      ),
    );
    expect(native.cancelCalls, 1);
    await _settle();
    expect(native.started, ['a1', 'b1'], reason: 'B jumps ahead of C');
    native.finish('b1');
    expect(await b, 'redirect:b1');
    await _settle();
    native.finish('c1');
    expect(await c, 'redirect:c1');
    expect(native.maxInFlight, 1);
  });

  test('maxWait bounds the wait in the queue', () async {
    final a = run('A', 'a1');
    final b = run('B', 'b1', maxWait: const Duration(milliseconds: 20));
    await expectLater(
      b,
      throwsA(
        isA<OidcInteractionInProgressException>().having(
          (e) => e.blockingOwnerId,
          'blockingOwnerId',
          'A',
        ),
      ),
    );
    native.finish('a1');
    expect(await a, 'redirect:a1');
    await _settle();
    expect(native.started, ['a1'], reason: 'the expired flow never starts');
  });

  test('maxWait does not end a flow that already started', () async {
    final a = run('A', 'a1', maxWait: const Duration(milliseconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    native.finish('a1');
    expect(await a, 'redirect:a1');
  });

  test('cancelOwner drops that owner queued flow without touching others',
      () async {
    final a = run('A', 'a1');
    final b = run('B', 'b1');
    await coordinator.cancelOwner('B');
    expect(await b, isNull);
    expect(native.cancelCalls, 0, reason: 'A is not cancelled');
    native.finish('a1');
    expect(await a, 'redirect:a1');
  });

  test(
      'cancelOwner closes that owner running flow; its call returns null '
      'and the next owner starts', () async {
    final a = run('A', 'a1');
    final b = run('B', 'b1');
    await _settle();
    await coordinator.cancelOwner('A');
    expect(native.cancelCalls, 1);
    expect(await a, isNull);
    await _settle();
    expect(native.started, ['a1', 'b1']);
    native.finish('b1');
    expect(await b, 'redirect:b1');
  });

  test('a cancelled flow returns null even if a redirect raced the cancel',
      () async {
    final a = coordinator.run<String>(
      ownerId: 'A',
      start: native.start('a1'),
      // A cancel that does not reach the native call in time.
      cancelNative: () async {},
    );
    await _settle();
    await coordinator.cancelOwner('A');
    native.finish('a1');
    expect(await a, isNull);
  });

  test('cancelAll ends every running and queued flow', () async {
    final a = run('A', 'a1');
    final b = run('B', 'b1');
    final c = run('C', 'c1');
    await _settle();
    await coordinator.cancelAll();
    expect(await a, isNull);
    expect(await b, isNull);
    expect(await c, isNull);
    await _settle();
    expect(native.started, ['a1']);
    expect(coordinator.isBusy, isFalse);
  });

  test('flows without an owner share one anonymous owner', () async {
    final first = coordinator.run<String>(
      ownerId: null,
      start: native.start('x1'),
      cancelNative: native.cancel,
    );
    await _settle();
    final second = coordinator.run<String>(
      ownerId: null,
      start: native.start('x2'),
      cancelNative: native.cancel,
    );
    expect(await first, isNull, reason: 'superseded by the same owner');
    await _settle();
    native.finish('x2');
    expect(await second, 'redirect:x2');
  });

  group('beforeQueuedStart', () {
    late Completer<void> gate;
    late int gateCalls;

    setUp(() {
      gate = Completer<void>();
      gateCalls = 0;
      coordinator = OidcInteractiveFlowCoordinator(
        beforeQueuedStart: () {
          gateCalls++;
          return gate.future;
        },
      );
    });

    test(
        'is awaited before a flow that had to wait, not before one that '
        'starts at once', () async {
      final a = run('A', 'a1');
      final b = run('B', 'b1');
      await _settle();
      expect(gateCalls, 0);
      native.finish('a1');
      await a;
      await _settle();
      expect(gateCalls, 1);
      expect(native.started, ['a1'], reason: 'B waits for the gate');
      gate.complete();
      await _settle();
      expect(native.started, ['a1', 'b1']);
      native.finish('b1');
      expect(await b, 'redirect:b1');
    });

    test('a flow cancelled while it waits for the gate never starts', () async {
      final a = run('A', 'a1');
      final b = run('B', 'b1');
      final c = run('C', 'c1');
      await _settle();
      native.finish('a1');
      await a;
      await _settle();
      await coordinator.cancelOwner('B');
      expect(await b, isNull);
      gate.complete();
      await _settle();
      expect(native.started, ['a1', 'c1']);
      native.finish('c1');
      expect(await c, 'redirect:c1');
    });
  });

  group('ownerOfNativeFlow', () {
    test(
        'attributes a native flow id to the owner whose call is in flight, '
        'and remembers it after the call ends', () async {
      expect(coordinator.ownerOfNativeFlow('n1'), isNull, reason: 'idle');
      final a = run('A', 'a1');
      await _settle();
      expect(coordinator.ownerOfNativeFlow('n1'), 'A');
      native.finish('a1');
      await a;
      final b = run('B', 'b1');
      await _settle();
      expect(coordinator.ownerOfNativeFlow('n1'), 'A', reason: 'late event');
      expect(coordinator.ownerOfNativeFlow('n2'), 'B');
      expect(coordinator.ownerOfNativeFlow(null), isNull);
      native.finish('b1');
      await b;
    });

    test('an anonymous flow has no owner', () async {
      final x = coordinator.run<String>(
        ownerId: null,
        start: native.start('x1'),
        cancelNative: native.cancel,
      );
      await _settle();
      expect(coordinator.ownerOfNativeFlow('n1'), isNull);
      native.finish('x1');
      await x;
    });
  });

  test('stress: five owners logging in at once all complete, one at a time',
      () async {
    final calls = [
      for (final o in ['A', 'B', 'C', 'D', 'E']) run(o, o),
    ];
    for (final o in ['A', 'B', 'C', 'D', 'E']) {
      await _settle();
      native.finish(o);
    }
    expect(await Future.wait(calls), [
      for (final o in ['A', 'B', 'C', 'D', 'E']) 'redirect:$o',
    ]);
    expect(native.maxInFlight, 1);
  });
}
