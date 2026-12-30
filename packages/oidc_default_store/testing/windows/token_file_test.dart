// The token file of the default store on Windows, through the real DPAPI and the
// real file system, in a temp folder.
//
// Outside test/ because it imports dart:ffi: a browser run compiles every file
// in test/ before it looks at @TestOn.
@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:oidc_default_store/src/windows_dpapi.dart';
import 'package:oidc_default_store/src/windows_token_file.dart';

import 'windows_app.dart';

const _tokens = OidcStoreNamespace.secureTokens;

void main() {
  late WindowsApp app;

  setUp(() => app = WindowsApp());

  Future<OidcDefaultStore> startSignedIn() async {
    final store = await app.start();
    await store.setMany(_tokens, values: {'token': 'secret-1', 'client': 'c'});
    return store;
  }

  Future<Map<String, String>> readAll(OidcDefaultStore store) =>
      store.getMany(_tokens, keys: {'token', 'client'});

  const signedIn = {'token': 'secret-1', 'client': 'c'};

  WindowsTokenFile open() => WindowsTokenFile(() async => app.folder.path);

  final damages = <String, Uint8List Function(Uint8List)>{
    'cut in half': (bytes) => bytes.sublist(0, bytes.length ~/ 2),
    'empty': (_) => Uint8List(0),
    'refused by Windows': (bytes) =>
        Uint8List.fromList(bytes)..last = bytes.last ^ 1,
  };
  for (final MapEntry(key: name, value: damage) in damages.entries) {
    test('a file that is $name stays, every read throws, and the tokens are '
        'back when the file is', () async {
      await startSignedIn();
      final file = app.tokenFile;
      final whole = file.readAsBytesSync();
      final damaged = damage(whole);
      file.writeAsBytesSync(damaged);

      final store = await app.start();
      for (var i = 0; i < 2; i++) {
        await expectLater(readAll(store), throwsA(isA<OidcException>()));
        expect(file.existsSync(), isTrue);
        expect(file.readAsBytesSync(), damaged);
      }

      file.writeAsBytesSync(whole);
      expect(await readAll(store), signedIn);
    });
  }

  test('a file that another program has locked is not empty: reads and writes '
      'throw, and no token is lost', () async {
    final store = await startSignedIn();
    final other = app.tokenFile.openSync(mode: FileMode.append)..lockSync();

    final fails = throwsA(
      isA<OidcException>().having(
        (e) => e.internalException,
        'internalException',
        isA<TokenFileException>().having(
          (e) => e.unreadable,
          'unreadable',
          isFalse,
        ),
      ),
    );
    await expectLater(readAll(store), fails);
    await expectLater(store.set(_tokens, key: 'token', value: 'x'), fails);

    other
      ..unlockSync()
      ..closeSync();
    expect(await readAll(store), signedIn);
  });

  test('a write waits while another program has the file open for longer than '
      'a read would wait', () async {
    final store = await startSignedIn();
    // Without a lock, as a backup program opens it.
    final other = app.tokenFile.openSync();
    final closed = Future.delayed(const Duration(seconds: 2), other.closeSync);
    await store.set(_tokens, key: 'token', value: 'secret-2');
    await closed;
    expect(await readAll(store), {...signedIn, 'token': 'secret-2'});
  });

  test('a file that is locked for a moment is read', () async {
    final store = await startSignedIn();
    final other = app.tokenFile.openSync(mode: FileMode.append)..lockSync();
    Timer(const Duration(milliseconds: 150), () {
      other
        ..unlockSync()
        ..closeSync();
    });
    expect(await readAll(store), signedIn);
  });

  test('a write replaces the file and never changes it in place', () async {
    final store = await startSignedIn();
    final file = app.tokenFile;
    final before = file.readAsBytesSync();
    // A second name for the same file: it shows what happens to the content
    // that was there before the write.
    final link = '${app.folder.path}\\link';
    final made = Process.runSync('cmd', [
      '/c',
      'mklink',
      '/H',
      link,
      file.path,
    ]);
    expect(made.exitCode, 0);

    await store.set(_tokens, key: 'token', value: 'secret-2');
    expect(File(link).readAsBytesSync(), before);
    expect(await readAll(store), {...signedIn, 'token': 'secret-2'});
  });

  test('a write to a file that cannot be replaced ends with an error, and the '
      'next one works', () async {
    final store = await startSignedIn();
    final file = app.tokenFile;
    void attrib(String flag) =>
        expect(Process.runSync('attrib', [flag, file.path]).exitCode, 0);

    attrib('+R');
    addTearDown(() {
      if (file.existsSync()) attrib('-R');
    });
    Object? error;
    final write = store
        .set(_tokens, key: 'token', value: 'secret-2')
        .onError((e, _) => error = e);
    try {
      await write.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      attrib('-R');
      await write;
      fail('The write did not end.');
    }
    expect(error, isA<OidcException>());
    expect(await readAll(store), signedIn);

    attrib('-R');
    await store.set(_tokens, key: 'token', value: 'secret-2');
    expect(await readAll(store), {...signedIn, 'token': 'secret-2'});
  });

  group('starting over', () {
    List<File> kept() => [
      for (final entry in app.folder.listSync())
        if (entry is File && entry.path.contains('.unreadable-')) entry,
    ];

    File aside(int number) => File('${app.tokenFile.path}.unreadable-$number');

    /// Makes Windows refuse the content of [file], or accept it again.
    void flip(File file) =>
        file.writeAsBytesSync(file.readAsBytesSync()..last ^= 1);

    /// Damages the file and gives it an earlier time than the last one: the
    /// clock can be set back.
    var age = 0;
    Uint8List damageAgain() {
      final file = app.tokenFile;
      flip(file);
      file.setLastModifiedSync(DateTime(2026).subtract(Duration(days: age++)));
      return file.readAsBytesSync();
    }

    const a = 'oidc.a.secureTokens.';
    const b = 'oidc.b.secureTokens.';
    Map<String, String> session(String prefix, String user) => {
      '${prefix}currentToken': user,
      importMark(prefix): '',
    };

    test('a sign-in works while the old content cannot be decrypted, and the '
        'old file is kept under another name', () async {
      final store = await startSignedIn();
      final damaged = damageAgain();

      await store.set(_tokens, key: 'currentToken', value: 'secret-2');
      expect(await store.getMany(_tokens, keys: {'currentToken', 'client'}), {
        'currentToken': 'secret-2',
        // What this run knows of the client goes with the token.
        'client': 'c',
      });
      expect(kept().single.readAsBytesSync(), damaged);
    });

    test('at most three old files are kept, the newest ones', () async {
      final store = await startSignedIn();
      final damaged = <Uint8List>[];
      for (var i = 0; i < 5; i++) {
        damaged.add(damageAgain());
        await store.set(_tokens, key: 'token', value: 'secret-$i');
      }
      expect([
        for (final file in kept()) file.readAsBytesSync(),
      ], unorderedEquals(damaged.skip(2)));
    });

    test('once Windows can decrypt the old file again, the session of another '
        'manager is back, and the next write deletes that file', () async {
      const key = 'currentToken';
      final store = await app.start();
      await store.set(_tokens, key: key, value: 'old');
      await store.set(_tokens, key: key, value: 'other', managerId: 'second');
      damageAgain();
      await store.set(_tokens, key: key, value: 'new');

      Future<String?> other(OidcDefaultStore store) =>
          store.get(_tokens, key: key, managerId: 'second');
      await expectLater(
        other(await app.start()),
        throwsA(isA<OidcException>()),
      );

      flip(kept().single);
      final next = await app.start();
      expect(await other(next), 'other');
      expect(await next.get(_tokens, key: key), 'new');
      expect(kept(), hasLength(1), reason: 'a read deletes nothing');

      await next.set(_tokens, key: 'nonce', value: 'n');
      expect(kept(), isEmpty);
      expect(await other(await app.start()), 'other');
    });

    test('what was set aside last counts as the newest, also after a file that '
        'has a time in its name', () async {
      for (final last in [9, 1767225600000]) {
        app = WindowsApp();
        final file = open();
        await file.change(session(a, 'new'));
        aside(
          last,
        ).writeAsBytesSync(dpapiProtect(encodeTokens(session(a, 'old'))));
        flip(app.tokenFile);
        await file.change(session(b, 'b'), startOver: true);

        flip(aside(last + 1));
        expect(await file.read(), {...session(a, 'new'), ...session(b, 'b')});
      }
    });

    for (final MapEntry(key: name, value: damage) in damages.entries) {
      test(
        'a file that is $name is kept too, and nothing older counts, because '
        'a sign-out can have been in it',
        () async {
          final file = open();
          await file.change(session(a, 'a'));
          app.tokenFile.copySync(aside(1).path);
          final older = aside(1).readAsBytesSync();
          app.tokenFile.writeAsBytesSync(
            dpapiProtect(encodeTokens({importMark(a): ''})),
          );
          final damaged = damage(app.tokenFile.readAsBytesSync());
          app.tokenFile.writeAsBytesSync(damaged);

          expect(await file.change(session(b, 'b'), startOver: true), isTrue);
          await file.change({'more': 'x'});

          expect(await file.read(), {
            ...session(b, 'b'),
            'more': 'x',
            TokenFile.startedOver: '',
          });
          expect(aside(2).readAsBytesSync(), damaged);
          expect(aside(1).readAsBytesSync(), older);
        },
      );
    }

    test('a missing file next to one that was set aside is not an empty '
        'one', () async {
      final file = open();
      await file.change(session(a, 'a'));
      flip(app.tokenFile);
      app.tokenFile.renameSync(aside(1).path);

      expect(await file.read(), {TokenFile.startedOver: ''});
      await file.change(session(b, 'b'));
      expect(await file.read(), {
        ...session(b, 'b'),
        TokenFile.startedOver: '',
      });

      flip(aside(1));
      expect(await file.read(), {...session(a, 'a'), ...session(b, 'b')});
      app.tokenFile.deleteSync();
      await file.change({'more': 'x'});
      expect(await file.read(), {...session(a, 'a'), 'more': 'x'});
      expect(kept(), isEmpty);
    });

    test('a change deletes only what it has merged', () async {
      final file = open();
      for (final (number, user) in [(1, 'a'), (2, 'b'), (3, 'c')]) {
        aside(number).writeAsBytesSync(
          dpapiProtect(encodeTokens(session('oidc.$user.secureTokens.', user))),
        );
      }
      flip(aside(2));
      const c = 'oidc.c.secureTokens.';

      await file.change({'more': 'x'});
      expect(
        kept().map((file) => file.path),
        unorderedEquals([aside(1).path, aside(2).path]),
      );
      expect(await file.read(), {
        ...session(c, 'c'),
        'more': 'x',
        TokenFile.startedOver: '',
      });

      flip(aside(2));
      await file.change({'more': null});
      expect(kept(), isEmpty);
      expect(await file.read(), {
        ...session(a, 'a'),
        ...session(b, 'b'),
        ...session(c, 'c'),
      });
    });

    test('a file that cannot be kept is not replaced', () async {
      final file = open();
      await file.change(session(a, 'a'));
      final damaged = damageAgain();
      final inTheWay = Directory(aside(1).path)..createSync();
      await expectLater(
        file.change(session(b, 'b'), startOver: true),
        throwsA(
          isA<TokenFileException>().having(
            (e) => e.unreadable,
            'unreadable',
            isFalse,
          ),
        ),
      );
      expect(app.tokenFile.readAsBytesSync(), damaged);

      inTheWay.deleteSync();
      expect(await file.change(session(b, 'b'), startOver: true), isTrue);
      expect(aside(1).readAsBytesSync(), damaged);
    });

    test('a write that fails deletes nothing that was set aside', () async {
      final file = open();
      await file.change(session(b, 'b'));
      aside(1).writeAsBytesSync(dpapiProtect(encodeTokens(session(a, 'a'))));
      final inTheWay = Directory('${app.tokenFile.path}.tmp')..createSync();
      final fails = throwsA(isA<TokenFileException>());

      // It would have merged that file.
      await expectLater(file.change({'more': 'x'}), fails);
      expect(aside(1).existsSync(), isTrue);

      // It would have made a fourth one.
      for (final number in [2, 3]) {
        aside(number).writeAsBytesSync([number]);
      }
      app.tokenFile.writeAsStringSync('not encrypted');
      await expectLater(file.change({'more': 'x'}, startOver: true), fails);
      expect(
        [for (var i = 1; i < 5; i++) aside(i).existsSync()],
        [true, true, true, false],
      );

      inTheWay.deleteSync();
      expect(await file.change({'more': 'x'}, startOver: true), isTrue);
    });

    test('is repeated without a second copy if the app was stopped before the '
        'old file was replaced', () async {
      final file = open();
      await file.change(session(a, 'a'));
      final damaged = damageAgain();
      for (var i = 0; i < 2; i++) {
        app.tokenFile.writeAsBytesSync(damaged);
        await file.change(session(b, '$i'), startOver: true);
        expect(kept().single.readAsBytesSync(), damaged);
      }
    });

    test('does not wait for an old file that another program has locked, and '
        'keeps it', () async {
      final file = open();
      await file.change(session(b, 'b'));
      aside(1).writeAsBytesSync(dpapiProtect(encodeTokens(session(a, 'a'))));
      final other = aside(1).openSync(mode: FileMode.append)..lockSync();
      final waited = Stopwatch()..start();
      await file.change({'more': 'x'});
      // A write waits four seconds for its own file.
      expect(waited.elapsed, lessThan(const Duration(seconds: 3)));
      expect(await file.read(), {
        ...session(b, 'b'),
        'more': 'x',
        TokenFile.startedOver: '',
      });

      other.closeSync();
      expect(await file.read(), {
        ...session(b, 'b'),
        ...session(a, 'a'),
        'more': 'x',
      });
    });

    test('a sign-out does not start over: it throws, changes nothing and can '
        'be repeated', () async {
      final store = await startSignedIn();
      final file = app.tokenFile;
      final whole = file.readAsBytesSync();
      final damaged = damageAgain();

      Future<void> signOut() async =>
          store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));
      await expectLater(signOut(), throwsA(isA<OidcException>()));
      expect(file.readAsBytesSync(), damaged);
      expect(kept(), isEmpty);

      file.writeAsBytesSync(whole);
      await signOut();
      expect(await readAll(store), isEmpty);
      expect(await store.getAllKeys(_tokens), isEmpty);
    });

    test('a file that is only locked is not started over, whenever the lock '
        'ends', () async {
      final store = await startSignedIn();
      // The write gives up after about four seconds.
      for (final lockedFor in [300, 3900, 4300]) {
        final other = app.tokenFile.openSync(mode: FileMode.append)..lockSync();
        final unlocked = Future.delayed(
          Duration(milliseconds: lockedFor),
          other.closeSync,
        );
        await store.set(_tokens, key: 'new', value: 'x').onError((_, _) {});
        await unlocked;
        expect(kept(), isEmpty);
        expect(await readAll(store), signedIn);
      }
    });

    test('works in a folder whose path is too long to list', () async {
      // The second one is written in the form for long paths already.
      for (final (start, name) in [('', 'x'), (r'\\?\', 'y')]) {
        final parts = [
          '$start${app.folder.path}',
          for (var i = 0; i < 6; i++) name * 60,
        ];
        final file = WindowsTokenFile(() async => parts.join(r'\'));
        await file.change({'token': 'secret-1'});
        File(
          [...parts, WindowsTokenFile.fileName].join(r'\'),
        ).writeAsStringSync('not encrypted');

        for (final startsOver in [true, false]) {
          expect(
            await file.change({'token': '$startsOver'}, startOver: true),
            startsOver,
          );
          expect(await file.read(), {
            'token': '$startsOver',
            TokenFile.startedOver: '',
          });
        }
      }
    });
  });

  test('of two changes that must not replace each other, the first one '
      'counts', () async {
    final file = WindowsTokenFile(() async => app.folder.path);
    for (final value in ['first', 'second']) {
      await file.change({'token': value, 'mark': ''}, unless: 'mark');
    }
    expect(await file.read(), {'token': 'first', 'mark': ''});
  });

  test('calls of one app run in the order in which they are made', () async {
    final file = WindowsTokenFile(() async => app.folder.path);
    await Future.wait([
      for (var i = 0; i < 30; i++) file.change({'token': '$i'}),
    ]);
    expect(await file.read(), {'token': '29'});
  });

  test('only the current Windows user can decrypt the content', () {
    // The flags of the call are the 32-bit number at byte 40 of the result.
    // CRYPTPROTECT_LOCAL_MACHINE (4) would let every user of the PC decrypt it.
    final encrypted = dpapiProtect(Uint8List(8));
    expect(ByteData.sublistView(encrypted, 40).getUint32(0, Endian.little), 0);
  });

  test('changing any byte of the encrypted content is noticed', () {
    final content = Uint8List.fromList(utf8.encode('{"token":"secret-1"}'));
    final encrypted = dpapiProtect(content);
    expect(dpapiUnprotect(encrypted), content);
    for (var i = 0; i < encrypted.length; i++) {
      final changed = Uint8List.fromList(encrypted)..[i] ^= 1;
      Uint8List? decrypted;
      try {
        decrypted = dpapiUnprotect(changed);
      } on DpapiException {
        continue;
      }
      // A few bytes, such as the length of the description, don't matter.
      expect(decrypted, content, reason: 'byte $i');
    }
  });

  test('errors and logs never quote the tokens or the folder', () async {
    final log = <String>[];
    Logger.root.level = Level.ALL;
    final listener = Logger.root.onRecord.listen(
      (r) => log.add('${r.message} ${r.error} ${r.stackTrace}'),
    );
    addTearDown(listener.cancel);
    final store = await startSignedIn();
    final file = app.tokenFile;

    // What Windows decrypts without an error, but isn't a map of tokens.
    for (final content in ['{"token":"secret-1', '["secret-1"]', 'secret-1']) {
      file.writeAsBytesSync(dpapiProtect(utf8.encode(content)));
      try {
        await readAll(store);
        fail('The read did not throw.');
      } on OidcException catch (e, st) {
        log.add('$e ${e.internalException} ${e.internalStackTrace} $st');
      }
      await store.set(_tokens, key: 'token', value: 'secret-1');
    }
    final other = file.openSync(mode: FileMode.append)..lockSync();
    try {
      await readAll(store);
      fail('The read did not throw.');
    } on OidcException catch (e) {
      log.add('$e ${e.internalException}');
    }
    other.closeSync();
    app.pluginFile.writeAsBytesSync(
      dpapiProtect(utf8.encode('{"oidc.secureTokens.token":"secret-1')),
    );
    try {
      await open().readPluginValues('oidc.secureTokens.');
      fail('The read did not throw.');
    } on Exception catch (e, st) {
      log.add('$e $st');
    }
    expect(await open().removePluginValues('oidc.secureTokens.'), isFalse);

    expect(log, hasLength(greaterThanOrEqualTo(9)));
    expect(log.join(), isNot(contains('secret-1')));
    expect(log.join(), isNot(contains(app.folder.path)));
  });

  group('more than one process', () {
    // `flutter test` runs in <flutter>/bin/cache/artifacts/engine/windows-x64.
    final dart = File(
      '${File(Platform.resolvedExecutable).parent.path}'
      r'\..\..\..\dart-sdk\bin\dart.exe',
    ).absolute.path;
    // Compiled once, because each start from the source would take seconds.
    final folder = Directory.systemTemp.createTempSync('oidc_process');
    tearDownAll(() => folder.deleteSync(recursive: true));
    Future<String> compile() async {
      final program = '${folder.path}\\process.dill';
      final result = await Process.run(dart, [
        'compile',
        'kernel',
        r'testing\windows\token_file_process.dart',
        '-o',
        program,
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      return program;
    }

    late final program = compile();
    Future<Process> run(List<String> args) async =>
        Process.start(dart, [await program, app.folder.path, ...args]);

    test('writing at the same time loses nothing, and a reader always finds '
        'the file', () async {
      final file = open();
      await file.change({'before': 'x'});

      const count = 30;
      final others = [
        for (final name in ['b', 'c']) await run(['keys', name, '$count']),
      ];
      final errors = [
        for (final other in others) other.stderr.transform(utf8.decoder).join(),
      ];
      var running = true;
      final exits = Future.wait([for (final other in others) other.exitCode])
        ..whenComplete(() => running = false).ignore();
      // Two objects in this process, as two stores of one app have.
      final second = open();
      for (var i = 0; running || i < count; i++) {
        if (i < count) {
          await Future.wait([
            file.change({'a-$i': '$i'}),
            second.change({'d-$i': '$i'}),
          ]);
        }
        expect((await file.read())['before'], 'x');
      }
      expect(await exits, [0, 0], reason: (await Future.wait(errors)).join());
      expect(await file.read(), {
        'before': 'x',
        for (final name in ['a', 'b', 'c', 'd'])
          for (var i = 0; i < count; i++) '$name-$i': '$i',
      });
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a process that is killed while it writes leaves the old or the new '
        'content', () async {
      final file = open();
      final temporary = File('${app.folder.path}\\oidc_default_store.dat.tmp');
      var stoppedInTheMiddle = 0;
      for (var round = 0; round < 5; round++) {
        final other = await run(['generations']);
        var written = -1;
        final output = other.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .forEach((line) => written = int.parse(line));
        while (written < 1) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        while (!temporary.existsSync()) {
          await Future<void>.delayed(Duration.zero);
        }
        other.kill();
        await other.exitCode;
        await output;
        if (temporary.existsSync()) {
          stoppedInTheMiddle++;
        }

        final values = await file.read();
        final [first, second] = [
          for (final key in ['first', 'second'])
            int.parse(values[key]!.split(' ').first),
        ];
        expect(first, second);
        expect(first, isIn([written, written + 1]));
        expect(temporary.existsSync(), isFalse);
      }
      expect(stoppedInTheMiddle, greaterThan(0));
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
