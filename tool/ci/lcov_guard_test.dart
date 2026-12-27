// Self-test for tool/ci/lcov_guard.dart. Run from the repository root:
//
//   dart test tool/ci/lcov_guard_test.dart

import 'dart:io';

import 'package:test/test.dart';

import 'lcov_guard.dart';

const _record = '''
SF:/packages/oidc/lib/oidc.dart
DA:1,1
DA:2,0
LF:2
LH:1
end_of_record
''';

const _otherRecord = '''
SF:/packages/oidc_core/lib/oidc_core.dart
DA:3,1
LF:1
LH:1
end_of_record
''';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('lcov_guard_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String write(String name, String content) {
    final f = File('${tmp.path}/$name')..writeAsStringSync(content);
    return f.path;
  }

  GuardResult guard(
    List<String> paths, {
    GuardOptions options = const GuardOptions(),
    Set<String> existing = const {
      'packages/oidc/lib/oidc.dart',
      'packages/oidc_core/lib/oidc_core.dart',
    },
  }) => runGuard(paths, options, fileExists: existing.contains);

  group('parseLcov', () {
    test('reads well-formed records', () {
      final parsed = parseLcov('a.info', 'TN:\n$_record$_otherRecord');
      expect(parsed.errors, isEmpty);
      expect(parsed.records.map((r) => r.sourceFile), [
        '/packages/oidc/lib/oidc.dart',
        '/packages/oidc_core/lib/oidc_core.dart',
      ]);
      expect(parsed.records.first.line, 2);
    });

    test('reports a file cut off inside a record as truncated', () {
      final parsed = parseLcov(
        'a.info',
        '$_record'
            'SF:/packages/oidc_core/lib/oidc_core.dart\nDA:3,1\n',
      );
      expect(parsed.errors.single, contains('truncated'));
      expect(parsed.errors.single, contains('line 7'));
    });

    test('reports an SF: that opens before the previous record closes', () {
      final parsed = parseLcov('a.info', 'SF:/a.dart\nDA:1,1\n$_record');
      expect(parsed.errors.single, contains('missing end_of_record'));
    });

    test('reports data lines outside a record', () {
      final parsed = parseLcov('a.info', 'DA:1,1\n$_record');
      expect(parsed.errors.single, contains('DA: outside an SF: record'));
    });

    test('reports end_of_record without a record', () {
      final parsed = parseLcov('a.info', '${_record}end_of_record\n');
      expect(parsed.errors.single, contains('no open SF: record'));
    });

    test('reports lines that are not lcov', () {
      final parsed = parseLcov('a.info', '$_record<html>oops</html>\n');
      expect(parsed.errors.single, contains('not an lcov line'));
    });

    test('reports an LF: that is not a number', () {
      final parsed = parseLcov(
        'a.info',
        'SF:/a.dart\nDA:1,1\nLF:x\nend_of_record\n',
      );
      expect(parsed.errors.single, contains('LF: is not a number'));
    });

    test('accepts CRLF line endings and blank lines', () {
      final parsed = parseLcov(
        'a.info',
        '\r\n${_record.replaceAll('\n', '\r\n')}\r\n',
      );
      expect(parsed.errors, isEmpty);
      expect(parsed.records, hasLength(1));
    });
  });

  group('normalizeSourcePath', () {
    test('resolves a relative root before matching absolute paths', () {
      final here = Directory.current.path.replaceAll(r'\', '/');
      for (final root in ['.', './']) {
        expect(
          normalizeSourcePath('$here/packages/oidc/lib/oidc.dart', root),
          'packages/oidc/lib/oidc.dart',
        );
      }
    });

    test('strips the leading slash combine_coverage writes', () {
      expect(
        normalizeSourcePath('/packages/oidc/lib/oidc.dart', '/work/oidc'),
        'packages/oidc/lib/oidc.dart',
      );
    });

    test('strips the checkout root from an absolute path', () {
      expect(
        normalizeSourcePath(
          '/home/runner/work/oidc/oidc/packages/oidc/lib/oidc.dart',
          '/home/runner/work/oidc/oidc',
        ),
        'packages/oidc/lib/oidc.dart',
      );
    });

    test('keeps a path outside the checkout distinguishable', () {
      expect(
        normalizeSourcePath(
          '/Users/runner/work/oidc/oidc/packages/oidc/lib/oidc.dart',
          '/home/runner/work/oidc/oidc',
        ),
        'Users/runner/work/oidc/oidc/packages/oidc/lib/oidc.dart',
      );
    });

    test('accepts Windows separators', () {
      expect(
        normalizeSourcePath(
          r'D:\a\oidc\packages\oidc\lib\oidc.dart',
          r'D:\a\oidc',
        ),
        'packages/oidc/lib/oidc.dart',
      );
    });
  });

  group('runGuard', () {
    test('passes a good file', () {
      final result = guard([write('a.info', _record + _otherRecord)]);
      expect(result.ok, isTrue, reason: result.allErrors.join('\n'));
      expect(result.files.single.records, 2);
    });

    test('fails when no tracefile is given', () {
      final result = guard([]);
      expect(result.ok, isFalse);
      expect(result.errors.single, contains('no tracefile'));
    });

    test('fails on a missing file', () {
      final result = guard(['${tmp.path}/missing.info']);
      expect(result.ok, isFalse);
      expect(result.files.single.records, isNull);
      expect(result.files.single.errors.single, contains('does not exist'));
    });

    test('fails on an empty file', () {
      final result = guard([write('empty.info', '')]);
      expect(result.ok, isFalse);
      expect(result.allErrors.single, contains('0 record(s)'));
    });

    test('fails on a truncated file', () {
      final result = guard([
        write(
          'cut.info',
          '$_record'
              'SF:/packages/oidc_core/lib/oidc_core.dart\nDA:3',
        ),
      ]);
      expect(result.ok, isFalse);
      expect(result.allErrors.single, contains('truncated'));
    });

    test('--min-records raises the floor', () {
      final result = guard([
        write('a.info', _record),
      ], options: const GuardOptions(minRecords: 2));
      expect(result.allErrors.single, contains('expected at least 2'));
    });

    test('--no-duplicates fails on a source merged twice', () {
      final path = write('dup.info', _record + _otherRecord + _record);
      expect(guard([path]).ok, isTrue);
      final result = guard([
        path,
      ], options: const GuardOptions(noDuplicates: true));
      expect(result.allErrors.single, contains('repeats the record at line 1'));
    });

    test('--no-duplicates treats two spellings of one path as the same', () {
      final result = guard([
        write(
          'dup.info',
          '$_record${_record.replaceFirst('SF:/packages', 'SF:/work/packages')}',
        ),
      ], options: const GuardOptions(noDuplicates: true, repoRoot: '/work'));
      expect(result.allErrors.single, contains('repeats'));
    });

    test('--check-paths fails on a phantom source file', () {
      final result = guard([
        write(
          'a.info',
          '${_record}SF:/coverage/lib/src/facade.dart\n'
              'DA:1,1\nend_of_record\n',
        ),
      ], options: const GuardOptions(checkPaths: true));
      expect(
        result.allErrors.single,
        contains('SF:/coverage/lib/src/facade.dart is not a file'),
      );
    });

    test('--require-package counts SF: records only', () {
      // The old shell check, `grep -c "packages/$p/lib/"`, counted this file
      // as covering oidc_desktop because the text appears in a TN: line.
      final path = write('a.info', 'TN:packages/oidc_desktop/lib/\n$_record');
      final result = guard(
        [path],
        options: const GuardOptions(requiredPackages: ['oidc', 'oidc_desktop']),
      );
      expect(result.packageRecords, {'oidc': 1, 'oidc_desktop': 0});
      expect(
        result.allErrors.single,
        contains('no record covers packages/oidc_desktop/lib/'),
      );
    });

    test('--require-package does not match a package name prefix', () {
      final result = guard([
        write('a.info', _otherRecord),
      ], options: const GuardOptions(requiredPackages: ['oidc']));
      expect(result.packageRecords, {'oidc': 0});
      expect(result.ok, isFalse);
    });

    test('--require-package counts across files', () {
      final result = guard([
        write('a.info', _record),
        write('b.info', _otherRecord),
      ], options: const GuardOptions(requiredPackages: ['oidc', 'oidc_core']));
      expect(result.ok, isTrue, reason: result.allErrors.join('\n'));
    });

    test('--forbid-prefix fails on a path left unnormalized', () {
      final result = guard([
        write(
          'ios.info',
          _record.replaceFirst(
            'SF:/packages',
            'SF:/Users/runner/work/oidc/oidc/packages',
          ),
        ),
      ], options: const GuardOptions(forbiddenPrefixes: ['/Users/']));
      expect(result.allErrors.single, contains('still starts with /Users/'));
    });

    test('checks every file and reports each failure', () {
      final result = guard([
        write('good.info', _record),
        write('empty.info', ''),
        '${tmp.path}/missing.info',
      ]);
      expect(result.files.map((f) => f.errors.length), [0, 1, 1]);
    });

    test('toJson carries the schema and every failure', () {
      final json = guard([write('empty.info', '')]).toJson();
      expect(json['schema'], 'oidc.lcov_guard/1');
      expect(json['ok'], isFalse);
      expect((json['files']! as List).single, containsPair('records', 0));
    });
  });

  group('parseArgs', () {
    test('reads every option', () {
      final parsed = parseArgs([
        '--min-records',
        '3',
        '--no-duplicates',
        '--check-paths',
        '--require-package',
        'oidc',
        '--require-package',
        'oidc_core',
        '--forbid-prefix',
        '/Users/',
        '--repo-root',
        '/work',
        '--json',
        'out.json',
        'a.info',
        'b.info',
      ]);
      expect(parsed.paths, ['a.info', 'b.info']);
      expect(parsed.jsonPath, 'out.json');
      expect(parsed.options.minRecords, 3);
      expect(parsed.options.noDuplicates, isTrue);
      expect(parsed.options.checkPaths, isTrue);
      expect(parsed.options.requiredPackages, ['oidc', 'oidc_core']);
      expect(parsed.options.forbiddenPrefixes, ['/Users/']);
      expect(parsed.options.repoRoot, '/work');
    });

    test('rejects an unknown option', () {
      expect(() => parseArgs(['--bogus']), throwsFormatException);
    });

    test('rejects an option with no value', () {
      expect(() => parseArgs(['--require-package']), throwsFormatException);
    });

    test('rejects a non-numeric --min-records', () {
      expect(
        () => parseArgs(['--min-records', 'many', 'a.info']),
        throwsFormatException,
      );
    });
  });

  group('command line', () {
    ProcessResult run(List<String> args) => Process.runSync(
      Platform.resolvedExecutable,
      ['run', 'tool/ci/lcov_guard.dart', ...args],
      environment: {'GITHUB_STEP_SUMMARY': '${tmp.path}/summary.md'},
    );

    test('exits 0 and writes the summary for a good file', () {
      final r = run([write('a.info', _record), '--json', '${tmp.path}/r.json']);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(r.stdout, contains('lcov guard: passed'));
      expect(
        File('${tmp.path}/summary.md').readAsStringSync(),
        contains('lcov guard: passed'),
      );
      expect(
        File('${tmp.path}/r.json').readAsStringSync(),
        contains('"ok": true'),
      );
    });

    test('exits 1 with an annotation for a bad file', () {
      final r = run([write('empty.info', '')]);
      expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
      expect(r.stdout, contains('::error::'));
    });

    test('exits 1 when no file is given', () {
      expect(run([]).exitCode, 1);
    });

    test('exits 64 on bad arguments', () {
      expect(run(['--bogus']).exitCode, 64);
    });
  });
}
