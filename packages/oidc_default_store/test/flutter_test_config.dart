import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'support/web_storage.dart';

/// Runs before every test file in this package.
///
/// On the web, `OidcDefaultStore` reads and writes the page's real
/// `localStorage` and `sessionStorage`, and `flutter test --platform chrome`
/// runs every test file of the package in the same page, one after another,
/// in an order that changes between runs. Whatever one test leaves behind is
/// therefore seen by every later test, in this file or in another one.
/// Clearing the storage before each test makes every test start from the
/// same empty state no matter which file ran first. On the VM this is a
/// no-op: the tests there use in-memory shared_preferences instances.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(clearBrowserStorage);
  await testMain();
}
