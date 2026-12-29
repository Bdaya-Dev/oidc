import 'dart:io' show Platform;

import 'package:path_provider/path_provider.dart';

import 'token_file.dart';
import 'windows_token_file.dart';

/// Whether the default store keeps its tokens in a [WindowsTokenFile].
///
/// Not in `flutter test`: an app's tests replace `flutter_secure_storage` with
/// a mock, which has to work on a Windows machine like on any other, and they
/// must not write to the real folder of the app. An integration test runs the
/// real app and gets the real file.
bool get usesWindowsTokenFile {
  var inFlutterTest = false;
  assert(() {
    inFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
    return true;
  }(), 'Only asserts, so a release build never looks at the variable.');
  return Platform.isWindows && !inFlutterTest;
}

/// The token file in the app's support folder.
TokenFile openWindowsTokenFile() =>
    WindowsTokenFile(() async => (await getApplicationSupportDirectory()).path);
