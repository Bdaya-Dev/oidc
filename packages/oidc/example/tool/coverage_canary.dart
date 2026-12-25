// Fails when an E2E lcov report shows that a sign-in's coverage was not
// collected.
//
// Patrol collects coverage test by test. A test whose collection is missed
// leaves no error behind: the job stays green and the report still lists every
// file, only with no hits. The files below run on every sign-in and on no
// other test in patrol_test/, so a report without hits in them has lost the
// sign-in tests.
//
// Usage: dart run tool/coverage_canary.dart <lcov.info>...
// Exits 1 and prints `::error::` annotations for each report that fails.

import 'dart:io';

/// Files every sign-in runs, as they end in an `SF:` record. The package name
/// is matched without `packages/`, because reports made on macOS use paths
/// relative to the example.
const requiredFiles = [
  'oidc_core/lib/src/endpoints/facade.dart',
  'oidc_default_store/lib/src/oidc_default_store.dart',
];

/// The [requiredFiles] that have no line with a hit in the [lcov] report.
List<String> filesWithoutHits(String lcov) {
  final hit = <String>{};
  String? current;
  for (final line in lcov.split('\n')) {
    if (line.startsWith('SF:')) {
      final path = line.substring(3).trim().replaceAll(r'\', '/');
      current = requiredFiles.where(path.endsWith).firstOrNull;
    } else if (current != null && line.startsWith('DA:')) {
      final count = int.parse(line.substring(3).split(',')[1].trim());
      if (count > 0) {
        hit.add(current);
      }
    }
  }
  return [
    for (final file in requiredFiles)
      if (!hit.contains(file)) file,
  ];
}

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/coverage_canary.dart <lcov.info>...');
    exit(64);
  }
  for (final path in args) {
    final missing = filesWithoutHits(File(path).readAsStringSync());
    if (missing.isEmpty) {
      stdout.writeln('$path: has sign-in coverage');
      continue;
    }
    stdout.writeln(
      '::error::$path has no hits in ${missing.join(' and ')}, so the sign-in '
      "tests' coverage was not collected.",
    );
    exitCode = 1;
  }
}
