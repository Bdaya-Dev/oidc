// The tests of file_lock_test.dart, with the real flock of the system.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_default_store/src/file_lock.dart';
import 'package:oidc_default_store/src/token_file.dart';

const _patience = Duration(seconds: 20);

/// Adds 20 to the number in a file, with time for others to get in between.
Future<void> _countUp(String folder) async {
  final counter = File('$folder/counter');
  for (var i = 0; i < 20; i++) {
    await withFileLock('$folder/lock', _patience, () async {
      final before = int.parse(counter.readAsStringSync());
      await Future<void>.delayed(const Duration(milliseconds: 1));
      counter.writeAsStringSync('${before + 1}');
    });
  }
}

Future<void> _countUpInAnotherIsolate(String folder) =>
    Isolate.run(() => _countUp(folder));

/// Holds the lock for longer than any test runs.
Future<void> _hold((String path, SendPort held) message) {
  final (path, held) = message;
  return withFileLock(path, _patience, () {
    held.send(null);
    return Future<void>.delayed(const Duration(hours: 1));
  });
}

void main() {
  group(
    'withFileLock',
    skip: Platform.isWindows ? 'It has no flock.' : null,
    () {
      late Directory folder;
      late String path;

      setUp(() {
        folder = Directory.systemTemp.createTempSync('oidc_lock');
        addTearDown(() => folder.deleteSync(recursive: true));
        path = '${folder.path}/lock';
      });

      /// Expects that the lock is taken until [end] has run.
      Future<void> expectHeldUntil(Future<void> Function() end) async {
        var ran = false;
        final waited = Stopwatch()..start();
        await expectLater(
          withFileLock(
            path,
            const Duration(milliseconds: 200),
            () async => ran = true,
          ),
          throwsA(
            isA<TokenFileException>().having(
              (e) => e.unreadable,
              'unreadable',
              isFalse,
            ),
          ),
        );
        expect(ran, isFalse);
        expect(waited.elapsedMilliseconds, greaterThanOrEqualTo(200));

        await end();
        expect(await withFileLock(path, _patience, () async => 'mine'), 'mine');
      }

      test(
        'lets one call run at a time, in one isolate and in several',
        () async {
          final counter = File('${folder.path}/counter')
            ..writeAsStringSync('0');
          await Future.wait([
            for (var i = 0; i < 3; i++) _countUpInAnotherIsolate(folder.path),
            for (var i = 0; i < 2; i++) _countUp(folder.path),
          ]);
          expect(counter.readAsStringSync(), '100');
        },
      );

      test('waits for an isolate only while that one runs', () async {
        final held = ReceivePort();
        final ended = ReceivePort();
        final isolate = await Isolate.spawn(_hold, (
          path,
          held.sendPort,
        ), onExit: ended.sendPort);
        await held.first;
        await expectHeldUntil(() async {
          isolate.kill(priority: Isolate.immediate);
          await ended.first;
        });
      });

      test('waits for a process only while that one runs', () async {
        // `flutter test` runs in <flutter>/bin/cache/artifacts/engine/<system>.
        final dart = File(
          '${File(Platform.resolvedExecutable).parent.path}'
          '/../../../dart-sdk/bin/dart',
        ).absolute.path;
        final process = await Process.start(dart, [
          'test/support/file_lock_process.dart',
          path,
        ]);
        addTearDown(process.kill);
        process.stderr.transform(utf8.decoder).listen(printOnFailure);
        expect(
          await process.stdout.transform(utf8.decoder).first,
          contains('held'),
        );
        await expectHeldUntil(() async {
          process.kill(ProcessSignal.sigkill);
          await process.exitCode;
        });
      });

      test('waits only for a file that is busy, and reports every other error '
          'at once', () async {
        final isBusy = Platform.isMacOS ? 35 : 11;
        const interrupted = 4;
        const noLocks = 37;
        for (final (errors, result) in [
          ([interrupted, isBusy, interrupted, 0], 'mine'),
          ([isBusy, noLocks], null),
        ]) {
          final left = [...errors];
          final call = withFileLock(
            path,
            _patience,
            () async => 'mine',
            tryLock: (_) => left.removeAt(0),
          );
          if (result != null) {
            expect(await call, result);
          } else {
            await expectLater(
              call,
              throwsA(
                isA<TokenFileException>()
                    .having((e) => e.unreadable, 'unreadable', isFalse)
                    .having((e) => e.problem, 'problem', contains('$noLocks')),
              ),
            );
          }
          expect(left, isEmpty);
        }
        const badDescriptor = 9;
        expect(tryFileLock(-1), badDescriptor);
      });

      test(
        'opens the file for writing, which a network drive needs, and not for '
        'the programs that the app starts',
        skip: Platform.isLinux ? null : 'It reads /proc.',
        () => withFileLock(path, _patience, () async {
          final link = Directory('/proc/self/fd').listSync().singleWhere((f) {
            try {
              return Link(f.path).targetSync() == path;
            } on FileSystemException {
              return false;
            }
          });
          final info = File(
            link.path.replaceFirst('/fd/', '/fdinfo/'),
          ).readAsStringSync();
          final flags = int.parse(
            RegExp(r'flags:\s*(\d+)').firstMatch(info)![1]!,
            radix: 8,
          );
          const accessMode = 3;
          const closeOnExec = 0x80000;
          expect(flags & accessMode, 2, reason: 'O_RDWR');
          expect(flags & closeOnExec, closeOnExec);
        }),
      );

      test('is free after an error, and passes it on', () async {
        await expectLater(
          withFileLock<void>(path, _patience, () => throw StateError('x')),
          throwsStateError,
        );
        expect(await withFileLock(path, _patience, () async => 1), 1);
      });

      test('makes the folder, and leaves its path out of an error', () async {
        expect(
          await withFileLock(
            '${folder.path}/a/b/lock',
            _patience,
            () async => 1,
          ),
          1,
        );
        File('${folder.path}/file').createSync();
        await expectLater(
          withFileLock('${folder.path}/file/lock', _patience, () async => 1),
          throwsA(
            isA<TokenFileException>().having(
              (e) => '$e',
              'text',
              isNot(contains(folder.path)),
            ),
          ),
        );
      });
    },
  );
}
