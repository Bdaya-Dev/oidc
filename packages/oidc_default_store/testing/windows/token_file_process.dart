// A second process that uses the Windows token file, for
// token_file_test.dart. Plain Dart: `dart token_file_process.dart`.
import 'dart:io';

import 'package:oidc_default_store/src/windows_token_file.dart';

/// Arguments: the folder, then
/// - `keys <name> <count>`: writes `<name>-0` to `<name>-<count - 1>`, one at a
///   time;
/// - `generations`: rewrites two large values over and over, both with the same
///   number in front, and prints each number once it is written.
Future<void> main(List<String> args) async {
  final file = WindowsTokenFile(() async => args[0]);
  switch (args[1]) {
    case 'keys':
      for (var i = 0; i < int.parse(args[3]); i++) {
        await file.change({'${args[2]}-$i': '$i'});
      }
    case 'generations':
      final filling = 'x' * (4 << 20);
      for (var i = 0; ; i++) {
        await file.change({'first': '$i $filling', 'second': '$i $filling'});
        stdout.writeln(i);
      }
  }
}
