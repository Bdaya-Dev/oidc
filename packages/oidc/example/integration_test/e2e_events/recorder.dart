// Writes the harness's structured events (see schema.dart).
//
// Each app process writes its events to its own file,
// `<dir>/events-<proc>.jsonl`, one line per event, flushed as it is written. A
// process that dies mid-run leaves a file whose last plan has no `plan_end`,
// which the CI gate reports.
//
// <dir> is the OIDC_E2E_EVENTS_DIR dart-define when it is set (no CI job sets
// it today). Otherwise it is `<system temp>/oidc_e2e`, which on Android, iOS
// and macOS is inside the app's own sandbox. CI collects it from there:
//   * Android: MainActivityTest copies the directory into androidx.test's
//     TestStorage after each Dart test, before the orchestrator's
//     clearPackageData wipes the app's data, and Gradle pulls it to the host.
//   * linux and windows: the runner's temp directory (`$TMPDIR` or /tmp, and
//     the Windows temp path).
//   * macOS: the app's sandbox container under ~/Library/Containers.
//   * iOS: not collected yet; the files stay in the simulator's app container.
//
// On web there is no file system. Every event is also printed as
// `OIDC_E2E_EVENT <json>` (schema.dart's [e2eEventFramePrefix]); on web that
// console line is the only copy, and elsewhere it is a mirror for people
// reading the job log.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:oidc/oidc.dart';

import 'schema.dart';

/// Set by the linux and windows CI jobs to a directory in the workspace.
const String eventsDirOverride = String.fromEnvironment('OIDC_E2E_EVENTS_DIR');

const String _shard = String.fromEnvironment(
  'CONFORMANCE_SHARD',
  defaultValue: 'all',
);

/// The directory events are written to on this platform, or null on web.
String? eventsDirectory() {
  if (kIsWeb) {
    return null;
  }
  if (eventsDirOverride.isNotEmpty) {
    return eventsDirOverride;
  }
  return '${Directory.systemTemp.path}${Platform.pathSeparator}oidc_e2e';
}

/// The schema's platform name for the running platform.
String eventPlatform() {
  if (kIsWeb) {
    return 'web';
  }
  if (Platform.isAndroid) {
    return 'android';
  }
  if (Platform.isIOS) {
    return 'ios';
  }
  if (Platform.isMacOS) {
    return 'macos';
  }
  if (Platform.isWindows) {
    return 'windows';
  }
  return 'linux';
}

/// Writes events for one app process.
class E2eEventRecorder {
  E2eEventRecorder({
    required this.platform,
    required this.shard,
    required String harness,
    required bool ci,
    required bool tokenPresent,
    String? directory,
    String? proc,
    void Function(String line)? printLine,
    DateTime Function()? now,
  }) : proc = proc ?? _randomProc(),
       _printLine = printLine ?? print,
       _now = now ?? DateTime.now {
    if (directory != null) {
      _target = File(
        '$directory${Platform.pathSeparator}events-${this.proc}.jsonl',
      );
      _target!.parent.createSync(recursive: true);
    }
    emit('proc_start', {
      'harness': harness,
      'ci': ci,
      'token_present': tokenPresent,
    });
  }

  final String platform;
  final String shard;
  final String proc;
  final void Function(String line) _printLine;
  final DateTime Function() _now;
  File? _target;
  final Stopwatch _mono = Stopwatch()..start();
  var _seq = 0;

  /// The file this process writes, or null on web.
  File? get file => _target;

  /// Writes one event of [type] with [fields].
  ///
  /// String values are cut to [maxFieldLength]. A null value leaves an
  /// optional field out, and is written as null for a nullable field. Throws
  /// [StateError] when the result does not match the schema: an event the gate
  /// would reject is a harness bug, and failing here names the call that wrote
  /// it.
  void emit(String type, Map<String, Object?> fields) {
    final specs = eventFields[type] ?? const <String, FieldSpec>{};
    bool keep(String key, Object? value) =>
        value != null || specs[key]?.kind == FieldKind.nullableString;
    final event = <String, Object?>{
      'schema': e2eEventSchema,
      'seq': _seq,
      'proc': proc,
      'ts': _now().toUtc().toIso8601String(),
      'mono_ms': _mono.elapsedMilliseconds,
      'platform': platform,
      'shard': shard,
      'type': type,
      for (final MapEntry(:key, :value) in fields.entries)
        if (keep(key, value)) key: value == null ? null : _clipValue(value),
    };
    final errors = validateEvent(event);
    if (errors.isNotEmpty) {
      throw StateError('invalid $type event: ${errors.join('; ')}');
    }
    final line = jsonEncode(event);
    _target?.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    _seq++;
    _printLine('$e2eEventFramePrefix$line');
  }

  static Object? _clipValue(Object value) => switch (value) {
    final String s => clip(s),
    final List<Object?> l => [
      for (final e in l)
        if (e is String) clip(e) else e,
    ],
    _ => value,
  };

  static String _randomProc() {
    final r = Random.secure();
    return List.generate(
      8,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}

E2eEventRecorder? _instance;

/// Which harness runs this process: 'patrol' (patrol_test/) or 'flutter_test'
/// (integration_test/, the macOS job). The patrol entrypoints set it before
/// their first test.
String e2eHarness = 'flutter_test';

/// The recorder for this process, created on first use.
E2eEventRecorder e2eEvents() => _instance ??= E2eEventRecorder(
  platform: eventPlatform(),
  shard: _shard,
  harness: e2eHarness,
  ci: const bool.fromEnvironment('CI'),
  tokenPresent: const String.fromEnvironment(
    'OIDC_CONFORMANCE_TOKEN',
  ).isNotEmpty,
  directory: eventsDirectory(),
);

/// The class name and text of [error] and of its cause, for a `login_end` or
/// `logout_end` event. The cause is [OidcException.internalException].
Map<String, Object?> describeError(Object? error) {
  if (error == null) {
    return const {};
  }
  final cause = error is OidcException ? error.internalException : null;
  return {
    'error_class': error.runtimeType.toString(),
    'error': '$error',
    if (cause != null) 'cause_class': cause.runtimeType.toString(),
    if (cause != null) 'cause': '$cause',
  };
}
