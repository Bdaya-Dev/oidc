import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// `write <key> <file with the value> <result file>` or
/// `read <key> <result file>`.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  const storage = FlutterSecureStorage();
  final result = <String, Object?>{};
  try {
    if (args[0] == 'write') {
      final value = File(args[2]).readAsStringSync();
      await storage.write(key: args[1], value: value);
      result['now'] = await storage.read(key: args[1]);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      result['later'] = await storage.read(key: args[1]);
    } else {
      result['value'] = await storage.read(key: args[1]);
    }
  } catch (e) {
    result['error'] = '$e';
  }
  File(args.last).writeAsStringSync(jsonEncode(result), flush: true);
  exit(0);
}
