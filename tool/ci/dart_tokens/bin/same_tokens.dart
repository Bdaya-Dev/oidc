import 'dart:io';

import 'package:ci_dart_tokens/same_tokens.dart';

/// `dart run bin/same_tokens.dart BEFORE AFTER [BEFORE AFTER]...`
///
/// Exits 0 when every pair has the same tokens (comments left out), 1 at the
/// first pair that differs, 2 on any error. See [run].
void main(List<String> args) {
  exitCode = run(args, stdout);
}
