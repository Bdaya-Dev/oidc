import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/token.dart';

/// How two versions of a Dart file compare once comments are left out.
enum Verdict {
  /// Same tokens and the same `// @dart=` language version.
  same,

  /// A token or the language version differs.
  different,

  /// One version did not parse, so nothing can be concluded.
  unparsable,
}

/// The verdict for one pair of sources, with a line saying why.
class Comparison {
  Comparison(this.verdict, this.reason);

  final Verdict verdict;
  final String reason;
}

/// Compares [before] and [after] token by token.
///
/// Comments, doc comments included, sit in each token's `precedingComments`
/// and are never read. Whitespace is not a token. The `// @dart=x.y`
/// comment is the one comment that changes what code means, so its version
/// is compared too. Any syntax error in either version is [Verdict.unparsable].
Comparison compareSources(String before, String after) {
  final _Scanned a, b;
  try {
    a = _scan(before, 'before');
    b = _scan(after, 'after');
  } on FormatException catch (e) {
    return Comparison(Verdict.unparsable, e.message);
  }

  if (a.languageVersion != b.languageVersion) {
    return Comparison(
      Verdict.different,
      'language version ${a.languageVersion ?? 'default'} -> '
      '${b.languageVersion ?? 'default'}',
    );
  }
  // Both lists end with their EOF token, so when one stream is longer the
  // loop reaches a non-EOF token opposite the shorter one's EOF and reports
  // it; no separate length check is needed.
  for (var i = 0; i < a.tokens.length && i < b.tokens.length; i++) {
    final x = a.tokens[i];
    final y = b.tokens[i];
    if (x.type != y.type || x.lexeme != y.lexeme) {
      return Comparison(
        Verdict.different,
        'line ${a.line(x)} `${x.lexeme}` -> line ${b.line(y)} `${y.lexeme}`',
      );
    }
  }
  return Comparison(Verdict.same, '${a.tokens.length} tokens, same');
}

class _Scanned {
  _Scanned(this.tokens, this.languageVersion, this.line);

  final List<Token> tokens;
  final String? languageVersion;
  final int Function(Token) line;
}

/// The token stream of [source]. Throws a [FormatException] naming [which]
/// version when [source] does not parse.
_Scanned _scan(String source, String which) {
  final ParseStringResult result;
  try {
    result = parseString(content: source, throwIfDiagnostics: false);
  } on Object catch (e) {
    throw FormatException('$which: parser threw: $e');
  }
  if (result.errors.isNotEmpty) {
    final e = result.errors.first;
    final line = result.lineInfo.getLocation(e.offset).lineNumber;
    throw FormatException('$which: line $line: ${e.message}');
  }
  final tokens = <Token>[];
  Token token = result.unit.beginToken;
  while (true) {
    tokens.add(token);
    if (token.isEof) break;
    final next = token.next;
    if (next == null) {
      throw FormatException('$which: token stream ends without EOF');
    }
    token = next;
  }
  final version = result.unit.languageVersionToken;
  return _Scanned(
    tokens,
    version == null ? null : '${version.major}.${version.minor}',
    (t) => result.lineInfo.getLocation(t.offset).lineNumber,
  );
}

/// Exit codes of [run].
const exitSame = 0, exitDifferent = 1, exitError = 2;

/// Compares each `BEFORE AFTER` pair of files named in [args].
///
/// Returns [exitSame] when every pair has the same tokens, [exitDifferent]
/// at the first pair that differs, and [exitError] for bad arguments, an
/// unreadable file (including invalid UTF-8) or a file that does not parse.
int run(List<String> args, StringSink out) {
  if (args.isEmpty || args.length.isOdd) {
    out.writeln('usage: same_tokens.dart BEFORE AFTER [BEFORE AFTER]...');
    return exitError;
  }
  for (var i = 0; i < args.length; i += 2) {
    final String before, after;
    try {
      before = File(args[i]).readAsStringSync();
      after = File(args[i + 1]).readAsStringSync();
    } on Object catch (e) {
      out.writeln('pair ${i ~/ 2}: cannot read: $e');
      return exitError;
    }
    final c = compareSources(before, after);
    out.writeln('pair ${i ~/ 2}: ${c.verdict.name} (${c.reason})');
    switch (c.verdict) {
      case Verdict.same:
        continue;
      case Verdict.different:
        return exitDifferent;
      case Verdict.unparsable:
        return exitError;
    }
  }
  return exitSame;
}
