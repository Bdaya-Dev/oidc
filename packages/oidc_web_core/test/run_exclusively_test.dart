@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// Long enough that no test reaches it by accident.
const _never = Duration(minutes: 5);
const _soon = Duration(milliseconds: 300);

const _core = OidcWebCore();

/// Lets the browser hand out locks and run everything that waits for one.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 100));

int _names = 0;

/// A name of its own for each test, because the locks belong to the browser.
String _newName() =>
    'run-exclusively-test-${DateTime.now().microsecondsSinceEpoch}-${_names++}';

/// Replaces what the page sees as `navigator.locks`.
void _setLocks(JSAny? value) {
  final descriptor = JSObject()
    ..['value'] = value
    ..['configurable'] = true.toJS;
  globalContext
      .getProperty<JSObject>('Object'.toJS)
      .callMethod<JSAny?>(
        'defineProperty'.toJS,
        web.window.navigator,
        'locks'.toJS,
        descriptor,
      );
  // Deleting the page's own value shows the browser's again.
  addTearDown(() => (web.window.navigator as JSObject).delete('locks'.toJS));
}

/// Lets something happen right before the browser gets a request of the page.
void _changeLocks({
  Future<void> Function(String name)? beforeRequest,
  Future<void> Function(web.LockManager locks)? beforeQuery,
}) {
  final locks = web.window.navigator.locks;
  _setLocks(
    JSObject()
      ..['request'] = ((JSString name, JSObject options, JSFunction onAnswer) {
        Future<JSAny?> request() async {
          await beforeRequest?.call(name.toDart);
          return locks.request(name.toDart, options, onAnswer).toDart;
        }

        return request().toJS;
      }).toJS
      ..['query'] = (() {
        Future<web.LockManagerSnapshot> query() async {
          await beforeQuery?.call(locks);
          return locks.query().toDart;
        }

        return query().toJS;
      }).toJS,
  );
}

/// An empty page of the same origin.
web.HTMLIFrameElement _newFrame() {
  final frame = web.HTMLIFrameElement();
  web.document.body!.append(frame);
  // A tear-off of an external member isn't allowed.
  // ignore: unnecessary_lambdas
  addTearDown(() => frame.remove());
  return frame;
}

web.LockManager _frameLocks() => _newFrame().contentWindow!.navigator.locks;

void main() {
  test('the second one starts when the first has ended', () async {
    final name = _newName();
    final log = <String>[];
    final firstMayEnd = Completer<void>();
    final first = _core.runExclusively(name, (isExclusive) async {
      log.add('first starts, exclusive: ${isExclusive()}');
      await firstMayEnd.future;
      log.add('first ends');
      return 1;
    }, takeOverAfter: _never);
    await _settle();
    final second = _core.runExclusively(name, (isExclusive) async {
      log.add('second starts, exclusive: ${isExclusive()}');
      return 2;
    }, takeOverAfter: _never);

    await _settle();
    expect(log, ['first starts, exclusive: true']);

    firstMayEnd.complete();
    expect(await Future.wait([first, second]), [1, 2]);
    expect(log, [
      'first starts, exclusive: true',
      'first ends',
      'second starts, exclusive: true',
    ]);
  });

  test('another name does not wait', () async {
    final hangs = Completer<void>();
    addTearDown(hangs.complete);
    unawaited(
      _core.runExclusively(
        _newName(),
        (_) => hangs.future,
        takeOverAfter: _never,
      ),
    );
    expect(
      await _core.runExclusively(
        _newName(),
        (isExclusive) async => isExclusive(),
        takeOverAfter: _never,
      ),
      isTrue,
    );
  });

  test('an error reaches the caller and ends the turn', () async {
    final name = _newName();
    await expectLater(
      _core.runExclusively<void>(
        name,
        (_) async => throw StateError('mine'),
        takeOverAfter: _never,
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'mine')),
    );
    await expectLater(
      _core.runExclusively<void>(
        name,
        (_) => throw StateError('mine, at once'),
        takeOverAfter: _never,
      ),
      throwsStateError,
    );
    expect(
      await _core
          .runExclusively(name, (_) async => 'next', takeOverAfter: _never)
          .timeout(const Duration(seconds: 5)),
      'next',
    );
  });

  test('the code runs in the zone of the caller', () async {
    final seen = await runZoned(
      () => _core.runExclusively(
        _newName(),
        (_) async => Zone.current[#mark],
        takeOverAfter: _never,
      ),
      zoneValues: {#mark: 'the caller'},
    );
    expect(seen, 'the caller');
  });

  group('one that hangs', () {
    test('is replaced after the time limit, and both are told', () async {
      final name = _newName();
      final hangs = Completer<void>();
      late bool Function() firstIsExclusive;
      final first = _core.runExclusively(name, (isExclusive) async {
        firstIsExclusive = isExclusive;
        await hangs.future;
        return 'woke up';
      }, takeOverAfter: _never);
      await _settle();
      expect(firstIsExclusive(), isTrue);

      final waited = Stopwatch()..start();
      final secondIsExclusive = await _core.runExclusively(
        name,
        (isExclusive) async => isExclusive(),
        takeOverAfter: _soon,
      );
      expect(waited.elapsed, greaterThanOrEqualTo(_soon));
      expect(secondIsExclusive, isFalse);
      await _settle();
      expect(firstIsExclusive(), isFalse);

      // Losing the turn doesn't stop the first one, or make it fail.
      hangs.complete();
      expect(await first, 'woke up');

      expect(
        await _core.runExclusively(
          name,
          (isExclusive) async => isExclusive(),
          takeOverAfter: _never,
        ),
        isTrue,
      );
    });

    test('is replaced by one of those waiting, and never by two', () async {
      final name = _newName();
      final hangs = Completer<void>();
      addTearDown(hangs.complete);
      unawaited(
        _core.runExclusively(name, (_) => hangs.future, takeOverAfter: _never),
      );
      await _settle();

      var running = 0;
      var most = 0;
      final exclusive = await Future.wait([
        for (var i = 0; i < 4; i++)
          _core.runExclusively(name, (isExclusive) async {
            running++;
            most = running > most ? running : most;
            await _settle();
            running--;
            return isExclusive();
          }, takeOverAfter: _soon),
      ]);
      expect(most, 1);
      expect(exclusive.where((e) => !e), hasLength(1));
    });

    test('is replaced again when the next one hangs too', () async {
      final name = _newName();
      final hangs = Completer<void>();
      addTearDown(hangs.complete);
      Future<bool> run({required bool ends, required Duration limit}) =>
          _core.runExclusively(name, (isExclusive) async {
            if (!ends) await hangs.future;
            return isExclusive();
          }, takeOverAfter: limit);

      unawaited(run(ends: false, limit: _never));
      await _settle();
      unawaited(run(ends: false, limit: _soon));
      await Future<void>.delayed(_soon * 2);
      expect(
        await run(ends: true, limit: _soon).timeout(const Duration(seconds: 5)),
        isFalse,
      );
    });

    test('is not replaced when it ends just before that', () async {
      final name = _newName();
      final log = <String>[];
      final firstMayEnd = Completer<void>();
      final secondHasBegun = Completer<void>();
      _frameLocks().request(
        name,
        ((web.Lock lock) => firstMayEnd.future.toJS).toJS,
      );
      await _settle();
      _frameLocks().request(
        name,
        ((web.Lock lock) {
          log.add('second starts');
          secondHasBegun.complete();
          return _settle().then((_) => log.add('second ends')).toJS;
        }).toJS,
      );
      // So that it is in the queue before the page.
      await _settle();
      _changeLocks(
        beforeRequest: (requested) async {
          if (requested == name || firstMayEnd.isCompleted) return;
          firstMayEnd.complete();
          await secondHasBegun.future;
        },
      );

      final exclusive = await _core.runExclusively(name, (isExclusive) async {
        log.add('the page starts');
        return isExclusive();
      }, takeOverAfter: _soon);
      expect(log, ['second starts', 'second ends', 'the page starts']);
      expect(exclusive, isTrue);
    });

    test('waits again when it was replaced before it began', () async {
      final name = _newName();
      final log = <String>[];
      final other = _frameLocks();
      final otherHasBegun = Completer<void>();
      _changeLocks(
        beforeQuery: (locks) async {
          final snapshot = await locks.query().toDart;
          final isHeld = snapshot.held.toDart.any((lock) => lock.name == name);
          if (!isHeld || otherHasBegun.isCompleted) return;
          other.request(
            name,
            web.LockOptions(steal: true),
            ((web.Lock lock) {
              log.add('the other starts');
              otherHasBegun.complete();
              return _settle().then((_) => log.add('the other ends')).toJS;
            }).toJS,
          );
          await otherHasBegun.future;
        },
      );

      final exclusive = await _core.runExclusively(name, (isExclusive) async {
        log.add('the page starts');
        return isExclusive();
      }, takeOverAfter: _never);
      expect(log, ['the other starts', 'the other ends', 'the page starts']);
      expect(exclusive, isTrue);
    });

    test('is not mistaken for several that take their time', () async {
      final name = _newName();
      // This page has had the lock before.
      await _core.runExclusively(name, (_) async {}, takeOverAfter: _never);
      final log = <String>[];
      // Each needs less than the limit, both together need more. The browser
      // takes each frame for a page of its own.
      for (final frame in ['first', 'second']) {
        _frameLocks().request(
          name,
          ((web.Lock lock) {
            log.add('$frame starts');
            return Future<void>.delayed(
              _soon * 0.7,
            ).then((_) => log.add('$frame ends')).toJS;
          }).toJS,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      final exclusive = await _core.runExclusively(name, (isExclusive) async {
        log.add('the page starts');
        return isExclusive();
      }, takeOverAfter: _soon);
      expect(log, [
        'first starts',
        'first ends',
        'second starts',
        'second ends',
        'the page starts',
      ]);
      expect(exclusive, isTrue);
    });

    test('is replaced at once when it is closed', () async {
      final name = _newName();
      final frame = _newFrame();
      frame.contentWindow!.navigator.locks.request(
        name,
        ((web.Lock lock) => Completer<void>().future.toJS).toJS,
      );
      await _settle();
      final turn = _core.runExclusively(
        name,
        (isExclusive) async => isExclusive(),
        takeOverAfter: _never,
      );
      await _settle();
      frame.remove();
      expect(await turn.timeout(const Duration(seconds: 5)), isTrue);
    });
  });

  group('without a lock the code still runs, and is told', () {
    Future<bool> run() => _core
        .runExclusively(
          _newName(),
          (isExclusive) async => isExclusive(),
          takeOverAfter: _never,
        )
        .timeout(const Duration(seconds: 5));

    test('when the browser has no Web Locks', () async {
      _setLocks(null);
      expect(await run(), isFalse);
    });

    test('when the browser refuses the request', () async {
      JSAny? refuse() => throw StateError('refused');
      _setLocks(
        JSObject()
          ..['request'] = refuse.toJS
          ..['query'] = refuse.toJS,
      );
      expect(await run(), isFalse);
    });

    test('when the request fails later', () async {
      _setLocks(
        JSObject()
          ..['request'] = (() => Future<JSAny?>.error(
            StateError('refused'),
          ).toJS).toJS
          ..['query'] = (() => Future<JSAny?>.error(
            StateError('refused'),
          ).toJS).toJS,
      );
      expect(await run(), isFalse);
    });
  });

  test('a turn that was given up in time leaves no lock behind', () async {
    final name = _newName();
    await _core.runExclusively(name, (_) async {}, takeOverAfter: _never);
    await _settle();
    final snapshot = await web.window.navigator.locks.query().toDart;
    final names = [
      ...snapshot.held.toDart,
      ...snapshot.pending.toDart,
    ].map((lock) => lock.name);
    expect(names, isNot(contains(startsWith(name))));
  });
}
