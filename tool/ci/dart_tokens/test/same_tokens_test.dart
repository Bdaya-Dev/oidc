import 'dart:io';

import 'package:ci_dart_tokens/same_tokens.dart';
import 'package:test/test.dart';

const base = '''
/// Says hello.
library;

import 'dart:io';

// The greeting.
const greeting = 'hello';

/// Prints [greeting] [times] times.
void greet(int times) {
  for (var i = 0; i < times; i++) {
    stdout.writeln(greeting); // once per line
  }
}
''';

Verdict verdict(String before, String after) =>
    compareSources(before, after).verdict;

void main() {
  group('same tokens', () {
    test('identical source', () {
      expect(verdict(base, base), Verdict.same);
    });

    test('doc comment edited, added and removed', () {
      final after = base
          .replaceFirst('/// Says hello.', '/// Says hello to the world.')
          .replaceFirst(
            'void greet',
            '/// More docs.\n///\n/// ```dart\n'
                '/// greet(2);\n/// ```\nvoid greet',
          )
          .replaceFirst('/// Prints [greeting] [times] times.\n', '');
      expect(verdict(base, after), Verdict.same);
    });

    test('line and block comments edited', () {
      final after = base
          .replaceFirst('// The greeting.', '/* The greeting,\n   reworded. */')
          .replaceFirst('// once per line', '// TODO: batch these');
      expect(verdict(base, after), Verdict.same);
    });

    test('whitespace and line breaks', () {
      final after = base
          .replaceFirst(
            'void greet(int times) {',
            'void greet(\n    int times,\n)   {',
          )
          .replaceFirst("'hello';", "'hello' ;");
      // `int times,` adds a trailing comma token, so use a pure reflow.
      final reflowed = base
          .replaceAll('  ', '\t')
          .replaceFirst('void greet(int times) {', 'void greet(int times)\n{');
      expect(verdict(base, reflowed), Verdict.same);
      expect(verdict(base, after), Verdict.different);
    });

    test('an analyzer ignore comment', () {
      final after = base.replaceFirst(
        'const greeting',
        '// ignore: unused_element\nconst greeting',
      );
      expect(verdict(base, after), Verdict.same);
    });
  });

  group('different tokens', () {
    test('renamed identifier', () {
      expect(
        verdict(base, base.replaceFirst('greet(int', 'welcome(int')),
        Verdict.different,
      );
    });

    test('string literal content', () {
      expect(
        verdict(base, base.replaceFirst("'hello'", "'hullo'")),
        Verdict.different,
      );
    });

    test('code commented out', () {
      expect(
        verdict(
          base,
          base.replaceFirst(
            '    stdout.writeln(greeting);',
            '    // stdout.writeln(greeting);',
          ),
        ),
        Verdict.different,
      );
    });

    test('code uncommented', () {
      final before = base.replaceFirst('// The greeting.', '// const x = 1;');
      final after = base.replaceFirst('// The greeting.', 'const x = 1;');
      expect(verdict(before, after), Verdict.different);
    });

    test('appended declaration', () {
      expect(verdict(base, '$base\nvoid other() {}\n'), Verdict.different);
    });

    test('language version comment added or changed', () {
      expect(verdict(base, '// @dart=3.0\n$base'), Verdict.different);
      expect(
        verdict('// @dart=3.0\n$base', '// @dart=3.5\n$base'),
        Verdict.different,
      );
      expect(
        verdict('// @dart=3.0\n$base', '// @dart=3.0\n$base'),
        Verdict.same,
      );
    });
  });

  group('unparsable', () {
    test('a syntax error on either side', () {
      final broken = base.replaceFirst('i++) {', 'i++ {');
      expect(verdict(base, broken), Verdict.unparsable);
      expect(verdict(broken, base), Verdict.unparsable);
      expect(verdict(broken, broken), Verdict.unparsable);
    });

    test('an unterminated string', () {
      expect(
        verdict(base, base.replaceFirst("'hello';", "'hello;")),
        Verdict.unparsable,
      );
    });
  });

  group('run', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('same_tokens'));
    tearDown(() => dir.deleteSync(recursive: true));

    String write(String name, List<int> bytes) {
      final f = File('${dir.path}/$name')..writeAsBytesSync(bytes);
      return f.path;
    }

    String text(String name, String content) => write(name, content.codeUnits);

    int exit(List<String> args) => run(args, StringBuffer());

    test('every pair the same exits 0', () {
      final a = text('a', base);
      final b = text('b', base.replaceFirst('// The greeting.', '// Hi.'));
      expect(exit([a, b, a, a]), exitSame);
    });

    test('a later differing pair exits 1', () {
      final a = text('a', base);
      final c = text('c', base.replaceFirst("'hello'", "'bye'"));
      expect(exit([a, a, a, c]), exitDifferent);
    });

    test('a pair that does not parse exits 2', () {
      final a = text('a', base);
      final bad = text('bad', 'void f( {');
      expect(exit([a, bad]), exitError);
    });

    test('missing files, invalid UTF-8 and bad arguments exit 2', () {
      final a = text('a', base);
      final latin1 = write('l', [0x2f, 0x2f, 0x20, 0xe9, 0x0a]);
      expect(exit([a, '${dir.path}/missing']), exitError);
      expect(exit([a, latin1]), exitError);
      expect(exit([]), exitError);
      expect(exit([a]), exitError);
    });
  });
}
