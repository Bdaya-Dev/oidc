// Self-test for tool/ci/pana_gate.dart. Run from the repository root:
//
//   dart test tool/ci/pana_gate_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'pana_gate.dart';

String _summary({
  List<Map<String, Object?>>? sections,
  List<String> tags = const ['sdk:dart', 'is:wasm-ready'],
  String? errorMessage,
}) => jsonEncode({
  'packageName': 'oidc_core',
  'tags': tags,
  'report': {
    'sections':
        sections ??
        [
          {
            'id': 'convention',
            'title': 'Follow Dart file conventions',
            'grantedPoints': 30,
            'maxPoints': 30,
            'status': 'passed',
            'summary': '...',
          },
          {
            'id': 'platform',
            'title': 'Platform support',
            'grantedPoints': 10,
            'maxPoints': 20,
            'status': 'partial',
            'summary':
                'Package not compatible with runtime wasm: imports dart:html',
          },
        ],
  },
  'errorMessage': ?errorMessage,
});

void main() {
  group('checkPana', () {
    test('sums the section points', () {
      final r = checkPana(_summary(), minScore: 40);
      expect(r.ok, isTrue, reason: r.errors.join('\n'));
      expect((r.granted, r.max), (40, 50));
      expect(r.packageName, 'oidc_core');
    });

    test('fails below the minimum score', () {
      final r = checkPana(_summary(), minScore: 41);
      expect(
        r.errors.single,
        contains('scored 40/50, below the minimum of 41'),
      );
    });

    test('fails when pana wrote no report', () {
      final r = checkPana(
        jsonEncode({'packageName': 'x', 'errorMessage': 'pub get failed'}),
        minScore: 0,
      );
      expect(r.errors.single, contains('no report sections'));
      expect(r.errors.single, contains('pub get failed'));
    });

    test('fails on an empty section list even with a zero minimum', () {
      final r = checkPana(_summary(sections: []), minScore: 0);
      expect(r.ok, isFalse);
    });

    test('fails on a section without integer points', () {
      final r = checkPana(
        _summary(
          sections: [
            {'id': 'a', 'title': 'A', 'grantedPoints': '10', 'maxPoints': 10},
          ],
        ),
        minScore: 0,
      );
      expect(r.errors.single, contains('no integer grantedPoints/maxPoints'));
    });

    test('fails on output that is not JSON', () {
      // What the old step parsed: pana's text report.
      final r = checkPana('Points: 140/160.\n', minScore: 0);
      expect(r.errors.single, contains('not JSON'));
    });

    test('fails on JSON that is not an object', () {
      expect(checkPana('[]', minScore: 0).ok, isFalse);
    });

    test('checks required tags by exact match', () {
      final r = checkPana(
        _summary(tags: ['sdk:dart', 'is:wasm-ready-ish']),
        minScore: 0,
        requiredTags: ['is:wasm-ready'],
      );
      expect(
        r.errors.single,
        contains('missing the required pana tag is:wasm-ready'),
      );
      expect(r.platformSummary, contains('dart:html'));
    });

    test('passes when every required tag is present', () {
      final r = checkPana(
        _summary(),
        minScore: 0,
        requiredTags: ['is:wasm-ready', 'sdk:dart'],
      );
      expect(r.ok, isTrue, reason: r.errors.join('\n'));
    });

    test('renders a table with every section', () {
      final md = renderMarkdown(checkPana(_summary(), minScore: 0));
      expect(md, contains('| Platform support | 10/20 | partial |'));
      expect(md, contains('`is:wasm-ready`'));
    });
  });

  group('parseArgs', () {
    test('reads every option', () {
      final p = parseArgs([
        'pana.json',
        '--min-score',
        '120',
        '--require-tag',
        'is:wasm-ready',
      ]);
      expect(p.path, 'pana.json');
      expect(p.minScore, 120);
      expect(p.requiredTags, ['is:wasm-ready']);
    });

    test('rejects a missing file argument', () {
      expect(() => parseArgs(['--min-score', '1']), throwsFormatException);
    });

    test('rejects two file arguments', () {
      expect(() => parseArgs(['a.json', 'b.json']), throwsFormatException);
    });

    test('rejects an unknown option', () {
      expect(() => parseArgs(['a.json', '--bogus']), throwsFormatException);
    });

    test('rejects a non-numeric minimum', () {
      expect(
        () => parseArgs(['a.json', '--min-score', 'lots']),
        throwsFormatException,
      );
    });
  });

  group('command line', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('pana_gate_test'));
    tearDown(() => tmp.deleteSync(recursive: true));

    ProcessResult run(List<String> args) => Process.runSync(
      Platform.resolvedExecutable,
      ['run', 'tool/ci/pana_gate.dart', ...args],
      environment: {'GITHUB_STEP_SUMMARY': '${tmp.path}/summary.md'},
    );

    test('exits 0 on a passing summary and writes the step summary', () {
      final f = File('${tmp.path}/pana.json')..writeAsStringSync(_summary());
      final r = run([f.path, '--min-score', '40']);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(
        File('${tmp.path}/summary.md').readAsStringSync(),
        contains('40/50'),
      );
    });

    test('exits 1 and prints the platform section on a missing tag', () {
      final f = File('${tmp.path}/pana.json')
        ..writeAsStringSync(_summary(tags: []));
      final r = run([f.path, '--require-tag', 'is:wasm-ready']);
      expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
      expect(r.stdout, contains('::error::'));
      expect(r.stdout, contains('imports dart:html'));
    });

    test('exits 1 when the summary file does not exist', () {
      expect(run(['${tmp.path}/missing.json']).exitCode, 1);
    });

    test('exits 64 on bad arguments', () {
      expect(run([]).exitCode, 64);
    });
  });
}
