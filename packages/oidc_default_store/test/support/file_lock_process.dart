import 'dart:io';

import 'package:oidc_default_store/src/file_lock.dart';

/// Holds the lock of the file it is given until somebody ends it.
Future<void> main(List<String> args) =>
    withFileLock(args.single, const Duration(seconds: 20), () {
      stdout.writeln('held');
      return Future<void>.delayed(const Duration(hours: 1));
    });
