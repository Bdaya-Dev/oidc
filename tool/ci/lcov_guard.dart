// Checks lcov tracefiles before CI uploads or combines them.
//
// This replaces the shell pipelines that used to do the same job with
// `grep -c '^SF:' ... || true`, `sort | uniq -c | awk` and
// `grep -c "packages/$p/lib/"`. Those had two problems. `|| true` hid a missing
// or unreadable file, and the package check matched the text anywhere in the
// file, not only in an `SF:` record. Here each file is parsed into records and
// every check runs on the parsed records.
//
// Usage (from the repository root):
//
//   dart run tool/ci/lcov_guard.dart [options] <tracefile>...
//
// Options:
//   --min-records <n>         every file must hold at least n records
//                             (default 1).
//   --no-duplicates           no source file may appear in two records of the
//                             same file.
//   --check-paths             every record's source file must exist in the
//                             checkout (see [normalizeSourcePath]).
//   --require-package <name>  at least one record, across all files, must
//                             cover packages/<name>/lib/. Repeatable.
//   --forbid-prefix <prefix>  no record's raw SF: value may start with
//                             <prefix>. Repeatable.
//   --repo-root <dir>         the checkout root (default: the current
//                             directory).
//   --json <path>             also write the result as JSON
//                             (schema "oidc.lcov_guard/1").
//
// Exit codes: 0 when every check passes, 1 when a check fails (including a
// missing, unreadable or malformed file, or no tracefile at all), 64 for bad
// arguments. Each failure is printed as a GitHub `::error::` annotation, and a
// Markdown table is appended to $GITHUB_STEP_SUMMARY when that is set.

import 'dart:convert';
import 'dart:io';

/// The tags geninfo(1) documents for a tracefile. A line with any other tag is
/// reported, so a corrupted file can't pass as a short one.
const knownTags = {
  'TN',
  'VER',
  'SF',
  'FN',
  'FNL',
  'FNA',
  'FNDA',
  'FNF',
  'FNH',
  'BRDA',
  'BRF',
  'BRH',
  'DA',
  'LF',
  'LH',
};

/// One `SF:` ... `end_of_record` block.
class LcovRecord {
  LcovRecord(this.sourceFile, this.line);

  /// The raw `SF:` value.
  final String sourceFile;

  /// The 1-based line of the `SF:` entry in its file.
  final int line;
}

/// A parsed tracefile.
class LcovFile {
  LcovFile(this.path, this.records, this.errors);

  final String path;
  final List<LcovRecord> records;

  /// Structural problems found while parsing. A file with errors fails the
  /// guard even if every other check passes.
  final List<String> errors;
}

/// Parses [content] (the text of the tracefile at [path]).
///
/// Lines are `TAG:value` or `end_of_record`; blank lines are ignored. A record
/// opens at `SF:` and closes at `end_of_record`. A file that ends inside a
/// record was cut off, and is reported as truncated.
LcovFile parseLcov(String path, String content) {
  final records = <LcovRecord>[];
  final errors = <String>[];
  final lines = const LineSplitter().convert(content);
  LcovRecord? open;
  for (var i = 0; i < lines.length; i++) {
    final lineNo = i + 1;
    final line = lines[i].trimRight();
    if (line.isEmpty) {
      continue;
    }
    if (line == 'end_of_record') {
      if (open == null) {
        errors.add('$path:$lineNo: end_of_record with no open SF: record');
      }
      open = null;
      continue;
    }
    final colon = line.indexOf(':');
    final tag = colon <= 0 ? null : line.substring(0, colon);
    if (tag == null || !knownTags.contains(tag)) {
      errors.add('$path:$lineNo: not an lcov line: ${_clip(line)}');
      continue;
    }
    final value = line.substring(colon + 1);
    switch (tag) {
      case 'TN' || 'VER':
        // Allowed between records.
        break;
      case 'SF':
        if (open != null) {
          errors.add(
            '$path:$lineNo: SF: opens a record while the one from line '
            '${open.line} is still open (missing end_of_record)',
          );
        }
        if (value.isEmpty) {
          errors.add('$path:$lineNo: SF: with no source file');
        }
        open = LcovRecord(value, lineNo);
        records.add(open);
      default:
        if (open == null) {
          errors.add('$path:$lineNo: $tag: outside an SF: record');
        } else if ((tag == 'LF' || tag == 'LH') &&
            int.tryParse(value) == null) {
          errors.add('$path:$lineNo: $tag: is not a number: ${_clip(value)}');
        }
    }
  }
  if (open != null) {
    errors.add(
      '$path: truncated: the record opened at line ${open.line} '
      '(SF:${open.sourceFile}) never reaches end_of_record',
    );
  }
  return LcovFile(path, records, errors);
}

/// Maps an `SF:` value to a path relative to [repoRoot], using `/`.
///
/// combine_coverage writes repo-relative paths with a leading slash
/// (`/packages/oidc/lib/oidc.dart`), and the per-platform files carry the
/// runner's absolute checkout path. Both map to `packages/oidc/lib/oidc.dart`.
/// An absolute path outside [repoRoot] keeps its form minus the leading slash,
/// so it can't be mistaken for a file in the checkout.
String normalizeSourcePath(String sourceFile, String repoRoot) {
  var p = sourceFile.replaceAll(r'\', '/');
  var root = repoRoot.replaceAll(r'\', '/');
  // A relative root (`.`) must still match the absolute paths a runner writes.
  // A drive-letter root is absolute too, though Linux doesn't think so.
  if (!root.startsWith('/') &&
      !root.startsWith(RegExp('[A-Za-z]:/')) &&
      !Directory(repoRoot).isAbsolute) {
    root = Directory(
      repoRoot,
    ).absolute.uri.normalizePath().toFilePath().replaceAll(r'\', '/');
  }
  if (!root.endsWith('/')) {
    root = '$root/';
  }
  if (p.startsWith(root)) {
    return p.substring(root.length);
  }
  while (p.startsWith('/')) {
    p = p.substring(1);
  }
  return p;
}

/// What the guard is asked to check.
class GuardOptions {
  const GuardOptions({
    this.minRecords = 1,
    this.noDuplicates = false,
    this.checkPaths = false,
    this.requiredPackages = const [],
    this.forbiddenPrefixes = const [],
    this.repoRoot = '.',
  });

  final int minRecords;
  final bool noDuplicates;
  final bool checkPaths;
  final List<String> requiredPackages;
  final List<String> forbiddenPrefixes;
  final String repoRoot;
}

/// The outcome for one tracefile.
class FileResult {
  FileResult(this.path, this.records, this.errors);

  final String path;

  /// Number of records, or null when the file could not be read.
  final int? records;
  final List<String> errors;
}

/// The outcome of a guard run.
class GuardResult {
  GuardResult(this.files, this.errors, this.packageRecords);

  final List<FileResult> files;

  /// Failures that belong to the whole run rather than one file.
  final List<String> errors;

  /// For each required package, how many records cover it.
  final Map<String, int> packageRecords;

  Iterable<String> get allErrors => [
    for (final f in files) ...f.errors,
    ...errors,
  ];

  bool get ok => allErrors.isEmpty;

  Map<String, Object?> toJson() => {
    'schema': 'oidc.lcov_guard/1',
    'ok': ok,
    'files': [
      for (final f in files)
        {'path': f.path, 'records': f.records, 'errors': f.errors},
    ],
    'required_packages': packageRecords,
    'errors': errors,
  };
}

/// Runs every check in [options] over [paths].
///
/// [fileExists] decides whether a normalized source path exists; it defaults
/// to the file system under [GuardOptions.repoRoot].
GuardResult runGuard(
  List<String> paths,
  GuardOptions options, {
  bool Function(String relativePath)? fileExists,
}) {
  final exists =
      fileExists ??
      (String rel) => File('${options.repoRoot}/$rel').existsSync();
  final files = <FileResult>[];
  final errors = <String>[];
  final packageRecords = {for (final p in options.requiredPackages) p: 0};

  if (paths.isEmpty) {
    errors.add('no tracefile was given, so there is no coverage to check');
  }

  for (final path in paths) {
    final file = File(path);
    if (!file.existsSync()) {
      files.add(FileResult(path, null, ['$path: file does not exist']));
      continue;
    }
    final String content;
    try {
      content = file.readAsStringSync();
    } on FileSystemException catch (e) {
      files.add(
        FileResult(path, null, ['$path: cannot be read: ${e.message}']),
      );
      continue;
    }
    final parsed = parseLcov(path, content);
    final fileErrors = [...parsed.errors];

    if (parsed.records.length < options.minRecords) {
      fileErrors.add(
        '$path: ${parsed.records.length} record(s), expected at least '
        '${options.minRecords}. A tracefile with no records means the run '
        'that wrote it executed no instrumented code.',
      );
    }

    final seen = <String, int>{};
    for (final record in parsed.records) {
      final rel = normalizeSourcePath(record.sourceFile, options.repoRoot);
      if (options.noDuplicates) {
        final first = seen[rel];
        if (first != null) {
          fileErrors.add(
            '$path:${record.line}: SF:${record.sourceFile} repeats the record '
            'at line $first; the same source was merged in twice',
          );
        } else {
          seen[rel] = record.line;
        }
      }
      if (options.checkPaths && (rel.isEmpty || !exists(rel))) {
        fileErrors.add(
          '$path:${record.line}: SF:${record.sourceFile} is not a file in '
          'this checkout',
        );
      }
      for (final prefix in options.forbiddenPrefixes) {
        if (record.sourceFile.startsWith(prefix)) {
          fileErrors.add(
            '$path:${record.line}: SF:${record.sourceFile} still starts with '
            '$prefix',
          );
        }
      }
      for (final pkg in options.requiredPackages) {
        if (rel.startsWith('packages/$pkg/lib/')) {
          packageRecords[pkg] = packageRecords[pkg]! + 1;
        }
      }
    }
    files.add(FileResult(path, parsed.records.length, fileErrors));
  }

  for (final entry in packageRecords.entries) {
    if (entry.value == 0) {
      errors.add(
        'no record covers packages/${entry.key}/lib/: that package\'s '
        'coverage was dropped before this point',
      );
    }
  }

  return GuardResult(files, errors, packageRecords);
}

/// A Markdown summary of [result] for $GITHUB_STEP_SUMMARY.
String renderMarkdown(GuardResult result) {
  final b = StringBuffer()
    ..writeln('### lcov guard: ${result.ok ? 'passed' : 'FAILED'}')
    ..writeln()
    ..writeln('| Tracefile | Records | Problems |')
    ..writeln('|---|---:|---:|');
  for (final f in result.files) {
    b.writeln('| `${f.path}` | ${f.records ?? '-'} | ${f.errors.length} |');
  }
  if (result.packageRecords.isNotEmpty) {
    b
      ..writeln()
      ..writeln('| Required package | Records |')
      ..writeln('|---|---:|');
    for (final e in result.packageRecords.entries) {
      b.writeln('| `${e.key}` | ${e.value} |');
    }
  }
  final errors = result.allErrors.toList();
  if (errors.isNotEmpty) {
    b.writeln();
    for (final e in errors.take(50)) {
      b.writeln('- $e');
    }
    if (errors.length > 50) {
      b.writeln('- ... and ${errors.length - 50} more');
    }
  }
  return b.toString();
}

/// Parses command-line [args]. Throws [FormatException] on bad input.
({GuardOptions options, List<String> paths, String? jsonPath}) parseArgs(
  List<String> args,
) {
  var minRecords = 1;
  var noDuplicates = false;
  var checkPaths = false;
  final required = <String>[];
  final forbidden = <String>[];
  var repoRoot = Directory.current.path;
  String? jsonPath;
  final paths = <String>[];

  String valueFor(int i) {
    if (i + 1 >= args.length) {
      throw FormatException('${args[i]} needs a value');
    }
    return args[i + 1];
  }

  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    switch (a) {
      case '--min-records':
        final n = int.tryParse(valueFor(i));
        if (n == null || n < 0) {
          throw FormatException(
            '--min-records needs a whole number, got '
            '${args[i + 1]}',
          );
        }
        minRecords = n;
        i++;
      case '--no-duplicates':
        noDuplicates = true;
      case '--check-paths':
        checkPaths = true;
      case '--require-package':
        required.add(valueFor(i));
        i++;
      case '--forbid-prefix':
        forbidden.add(valueFor(i));
        i++;
      case '--repo-root':
        repoRoot = valueFor(i);
        i++;
      case '--json':
        jsonPath = valueFor(i);
        i++;
      default:
        if (a.startsWith('--')) {
          throw FormatException('unknown option $a');
        }
        paths.add(a);
    }
  }
  return (
    options: GuardOptions(
      minRecords: minRecords,
      noDuplicates: noDuplicates,
      checkPaths: checkPaths,
      requiredPackages: required,
      forbiddenPrefixes: forbidden,
      repoRoot: repoRoot,
    ),
    paths: paths,
    jsonPath: jsonPath,
  );
}

String _clip(String s) => s.length <= 120 ? s : '${s.substring(0, 120)}...';

void main(List<String> args) {
  final ({GuardOptions options, List<String> paths, String? jsonPath}) parsed;
  try {
    parsed = parseArgs(args);
  } on FormatException catch (e) {
    stderr
      ..writeln('lcov_guard: ${e.message}')
      ..writeln(
        'usage: dart run tool/ci/lcov_guard.dart [--min-records n] '
        '[--no-duplicates] [--check-paths] [--require-package name]... '
        '[--forbid-prefix prefix]... [--repo-root dir] [--json path] '
        '<tracefile>...',
      );
    exit(64);
  }

  final result = runGuard(parsed.paths, parsed.options);

  for (final f in result.files) {
    stdout.writeln(
      'lcov guard: ${f.path}: ${f.records ?? 'unreadable'} record(s), '
      '${f.errors.length} problem(s)',
    );
  }
  for (final e in result.packageRecords.entries) {
    stdout.writeln('lcov guard: packages/${e.key}/lib/: ${e.value} record(s)');
  }
  for (final e in result.allErrors) {
    // An annotation is one line; GitHub drops everything after a newline.
    stdout.writeln('::error::${e.replaceAll('\n', ' ')}');
  }
  stdout.writeln('lcov guard: ${result.ok ? 'passed' : 'failed'}');

  if (parsed.jsonPath != null) {
    File(parsed.jsonPath!)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(result.toJson()),
      );
  }
  final summary = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (summary != null && summary.isNotEmpty) {
    File(
      summary,
    ).writeAsStringSync(renderMarkdown(result), mode: FileMode.append);
  }

  exit(result.ok ? 0 : 1);
}
