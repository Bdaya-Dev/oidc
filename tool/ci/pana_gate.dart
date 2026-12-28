// Decides the pana job's result from `pana --json` output.
//
// The job used to run pana twice: once in text mode, cutting the score out of
// the "Points: x/y" line with sed, and once with --json for the tags. This
// reads the one JSON summary for both.
//
// Usage:
//
//   dart run tool/ci/pana_gate.dart <pana.json> [--min-score <n>]
//       [--require-tag <tag>]...
//
// The score is the sum of `grantedPoints` over `report.sections`, which is the
// figure pana prints as "Points:". A summary with no report sections fails,
// because pana writes one only when it finished scoring.
//
// Exit codes: 0 pass, 1 a check failed or the summary is missing or
// malformed, 64 bad arguments. Failures are printed as `::error::`
// annotations, and a table of the sections is appended to
// $GITHUB_STEP_SUMMARY when that is set.

import 'dart:convert';
import 'dart:io';

/// One scored section of the report.
class PanaSection {
  PanaSection(this.id, this.title, this.granted, this.max, this.status);

  final String id;
  final String title;
  final int granted;
  final int max;
  final String status;
}

/// The result of checking one pana summary.
class PanaGateResult {
  PanaGateResult({
    required this.packageName,
    required this.sections,
    required this.tags,
    required this.errors,
    this.platformSummary,
    this.panaErrorMessage,
  });

  final String? packageName;
  final List<PanaSection> sections;
  final List<String> tags;
  final List<String> errors;

  /// The platform section's text, shown when a required tag is missing; it
  /// names the import chain that cost the tag.
  final String? platformSummary;

  /// pana's own `errorMessage`, if it reported one.
  final String? panaErrorMessage;

  int get granted => sections.fold(0, (s, e) => s + e.granted);
  int get max => sections.fold(0, (s, e) => s + e.max);
  bool get ok => errors.isEmpty;
}

/// Checks [json] (the text of a `pana --json` summary).
PanaGateResult checkPana(
  String json, {
  required int minScore,
  List<String> requiredTags = const [],
}) {
  final errors = <String>[];
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException catch (e) {
    return PanaGateResult(
      packageName: null,
      sections: const [],
      tags: const [],
      errors: ['pana output is not JSON: ${e.message}'],
    );
  }
  if (decoded is! Map<String, Object?>) {
    return PanaGateResult(
      packageName: null,
      sections: const [],
      tags: const [],
      errors: ['pana output is not a JSON object'],
    );
  }

  final name = decoded['packageName'];
  final packageName = name is String ? name : null;
  final panaError = decoded['errorMessage'];
  final panaErrorMessage = panaError is String && panaError.isNotEmpty
      ? panaError
      : null;

  final sections = <PanaSection>[];
  String? platformSummary;
  final report = decoded['report'];
  final rawSections = report is Map<String, Object?>
      ? report['sections']
      : null;
  if (rawSections is! List || rawSections.isEmpty) {
    errors.add(
      'pana wrote no report sections, so it did not finish scoring'
      '${panaErrorMessage == null ? '' : ': $panaErrorMessage'}',
    );
  } else {
    for (final (i, s) in rawSections.indexed) {
      if (s is! Map<String, Object?> ||
          s['grantedPoints'] is! int ||
          s['maxPoints'] is! int) {
        errors.add('report section $i has no integer grantedPoints/maxPoints');
        continue;
      }
      final section = PanaSection(
        '${s['id']}',
        '${s['title']}',
        s['grantedPoints']! as int,
        s['maxPoints']! as int,
        '${s['status']}',
      );
      sections.add(section);
      if (section.id == 'platform' && s['summary'] is String) {
        platformSummary = s['summary']! as String;
      }
    }
  }

  final rawTags = decoded['tags'];
  final tags = [
    if (rawTags is List)
      for (final t in rawTags)
        if (t is String) t,
  ];

  final result = PanaGateResult(
    packageName: packageName,
    sections: sections,
    tags: tags,
    errors: errors,
    platformSummary: platformSummary,
    panaErrorMessage: panaErrorMessage,
  );
  final label = packageName ?? 'the package';
  if (errors.isEmpty && result.granted < minScore) {
    errors.add(
      '$label scored ${result.granted}/${result.max}, below the minimum of '
      '$minScore',
    );
  }
  for (final tag in requiredTags) {
    if (!tags.contains(tag)) {
      errors.add('$label is missing the required pana tag $tag');
    }
  }
  return result;
}

/// A Markdown summary of [result] for $GITHUB_STEP_SUMMARY.
String renderMarkdown(PanaGateResult result) {
  final b = StringBuffer()
    ..writeln(
      '### pana: ${result.packageName ?? '?'}: '
      '${result.granted}/${result.max} ${result.ok ? '' : '(FAILED)'}',
    )
    ..writeln()
    ..writeln('| Section | Points | Status |')
    ..writeln('|---|---:|---|');
  for (final s in result.sections) {
    b.writeln('| ${s.title} | ${s.granted}/${s.max} | ${s.status} |');
  }
  b
    ..writeln()
    ..writeln('Tags: ${result.tags.map((t) => '`$t`').join(' ')}');
  for (final e in result.errors) {
    b.writeln('- $e');
  }
  return b.toString();
}

({String path, int minScore, List<String> requiredTags}) parseArgs(
  List<String> args,
) {
  String? path;
  var minScore = 0;
  final tags = <String>[];
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    switch (a) {
      case '--min-score':
        if (i + 1 >= args.length) {
          throw const FormatException('--min-score needs a value');
        }
        final n = int.tryParse(args[++i]);
        if (n == null) {
          throw FormatException('--min-score needs a number, got ${args[i]}');
        }
        minScore = n;
      case '--require-tag':
        if (i + 1 >= args.length) {
          throw const FormatException('--require-tag needs a value');
        }
        tags.add(args[++i]);
      default:
        if (a.startsWith('--')) {
          throw FormatException('unknown option $a');
        }
        if (path != null) {
          throw FormatException('one summary file only, got $path and $a');
        }
        path = a;
    }
  }
  if (path == null) {
    throw const FormatException('the pana --json summary file is required');
  }
  return (path: path, minScore: minScore, requiredTags: tags);
}

void main(List<String> args) {
  final ({String path, int minScore, List<String> requiredTags}) parsed;
  try {
    parsed = parseArgs(args);
  } on FormatException catch (e) {
    stderr
      ..writeln('pana_gate: ${e.message}')
      ..writeln(
        'usage: dart run tool/ci/pana_gate.dart <pana.json> '
        '[--min-score n] [--require-tag tag]...',
      );
    exit(64);
  }

  final file = File(parsed.path);
  if (!file.existsSync()) {
    stdout.writeln('::error::pana summary ${parsed.path} does not exist');
    exit(1);
  }
  final result = checkPana(
    file.readAsStringSync(),
    minScore: parsed.minScore,
    requiredTags: parsed.requiredTags,
  );

  stdout.writeln(
    'pana: ${result.packageName}: ${result.granted}/${result.max} '
    '(minimum ${parsed.minScore})',
  );
  for (final s in result.sections) {
    stdout.writeln('  ${s.title}: ${s.granted}/${s.max} ${s.status}');
  }
  stdout.writeln('pana tags: ${result.tags.join(' ')}');
  if (result.panaErrorMessage != null) {
    stdout.writeln('pana reported: ${result.panaErrorMessage}');
  }
  for (final e in result.errors) {
    stdout.writeln('::error::${e.replaceAll('\n', ' ')}');
  }
  if (result.errors.any((e) => e.contains('required pana tag')) &&
      result.platformSummary != null) {
    stdout
      ..writeln('--- pana platform section ---')
      ..writeln(result.platformSummary);
  }

  final summary = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (summary != null && summary.isNotEmpty) {
    File(
      summary,
    ).writeAsStringSync(renderMarkdown(result), mode: FileMode.append);
  }
  exit(result.ok ? 0 : 1);
}
