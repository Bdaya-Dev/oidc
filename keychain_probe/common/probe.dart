// What the command line program and the app of this probe share.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'apple_keychain.dart';

const pluginService = 'flutter_secure_storage_service';

/// Where [report] writes its lines.
void Function(String line) write = print;

void report(String what, Object? result) =>
    write('PROBE ${jsonEncode({'what': what, 'result': result})}');

KeychainItem itemOf(List<int> data) {
  final random = Random.secure();
  return (
    data: Uint8List.fromList(data),
    stamp: Uint8List.fromList([
      for (var i = 0; i < 16; i++) random.nextInt(256),
    ]),
  );
}

/// The result of [call], or the status that it failed with.
Object? answer(Object? Function() call) {
  try {
    return switch (call()) {
      final KeychainItem item => 'item of ${item.data.length} bytes',
      final other => other,
    };
  } on KeychainException catch (e) {
    return 'status ${e.status}';
  }
}

/// One call of each kind, on an item of its own.
Map<String, Object?> everyCall(Keychain keychain, String service) {
  final first = itemOf([1]);
  final second = itemOf([2]);
  final third = itemOf([3]);
  return {
    'list, empty': answer(() => keychain.accounts(service)),
    'read, empty': answer(() => keychain.read(service, 'x')),
    'delete, empty': answer(() {
      keychain.delete(service, 'x');
      return 'done';
    }),
    'add': answer(() => keychain.add(service, 'x', first)),
    'add again': answer(() => keychain.add(service, 'x', second)),
    'list': answer(() => keychain.accounts(service)),
    'read has the stamp': answer(
      () => '${keychain.read(service, 'x')?.stamp}' == '${first.stamp}',
    ),
    'replace, wrong stamp': answer(
      () => keychain.replace(service, 'x', third, stamp: second.stamp),
    ),
    'content after that': answer(() => keychain.read(service, 'x')?.data),
    'replace': answer(
      () => keychain.replace(service, 'x', second, stamp: first.stamp),
    ),
    'content after that too': answer(() => keychain.read(service, 'x')?.data),
    'replace, old stamp': answer(
      () => keychain.replace(service, 'x', third, stamp: first.stamp),
    ),
    'delete': answer(() {
      keychain.delete(service, 'x');
      return 'done';
    }),
    'list at the end': answer(() => keychain.accounts(service)),
  };
}

Map<String, Object?> sizes(Keychain keychain, String service) => {
  for (final size in [4 << 10, 300 << 10, 1 << 20, 5 << 20])
    '$size bytes': () {
      final data = List.generate(size, (i) => i % 251);
      final watch = Stopwatch()..start();
      final item = itemOf(data);
      final added = answer(() => keychain.add(service, 'big', item));
      final replaced = answer(
        () => keychain.replace(service, 'big', itemOf(data), stamp: item.stamp),
      );
      final isSame = answer(() {
        final found = keychain.read(service, 'big')?.data;
        return found != null &&
            found.length == size &&
            Iterable<int>.generate(size).every((i) => found[i] == data[i]);
      });
      final time = watch.elapsedMilliseconds;
      answer(() {
        keychain.delete(service, 'big');
        return null;
      });
      return 'add $added, replace $replaced, same $isSame, $time ms';
    }(),
};

/// Adds [times] to the number in an item. Returns how often what happened.
Map<String, int> countUp(
  Keychain keychain,
  String service,
  int times, {
  String? lock,
}) {
  final seen = <String, int>{};
  void note(String what) => seen[what] = (seen[what] ?? 0) + 1;
  T locked<T>(T Function() body) {
    if (lock == null) {
      return body();
    }
    while (true) {
      try {
        File(lock).createSync(exclusive: true);
        break;
      } on FileSystemException {
        sleep(const Duration(milliseconds: 2));
      }
    }
    try {
      return body();
    } finally {
      File(lock).deleteSync();
    }
  }

  var done = 0;
  for (var tries = 0; done < times && tries < 5000; tries++) {
    try {
      final isDone = locked(() {
        final before = keychain.read(service, 'counter');
        if (before == null) {
          note('no item found');
          return false;
        }
        final next = int.parse(utf8.decode(before.data)) + 1;
        final isReplaced = keychain.replace(
          service,
          'counter',
          itemOf(utf8.encode('$next')),
          stamp: before.stamp,
        );
        note(isReplaced ? 'replaced' : 'refused');
        return isReplaced;
      });
      if (isDone) {
        done++;
      }
    } on KeychainException catch (e) {
      note('status ${e.status}');
    }
  }
  return seen;
}

/// Counts in several isolates at once.
Future<Map<String, Object?>> countInIsolates(
  SystemKeychain keychain,
  String service, {
  String? lock,
}) async {
  final start = itemOf(utf8.encode('0'));
  answer(() => keychain.add(service, 'counter', start));
  final watch = Stopwatch()..start();
  final seen = await Future.wait([
    for (var i = 0; i < 4; i++)
      Isolate.run(() => countUp(keychain, service, 25, lock: lock)),
  ]);
  final end = answer(
    () => utf8.decode(keychain.read(service, 'counter')?.data ?? [63]),
  );
  answer(() {
    keychain.delete(service, 'counter');
    return null;
  });
  return {
    'expected': 100,
    'counted': end,
    'milliseconds': watch.elapsedMilliseconds,
    'seen': seen,
  };
}
