import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

import 'support/web_storage.dart';

/// The longest a `testWidgets` test may run before it fails.
///
/// `testWidgets` runs its body in a fake-async zone, and on the web the
/// store's `init()` waits on IndexedDB and WebCrypto, which complete only on
/// the real event loop. A test that awaits them inside `testWidgets` without
/// `tester.runAsync` never finishes. The binding's own default would let it
/// sit for 10 minutes, longer than the CI step that runs the whole package,
/// so a hang would kill the step without saying which test hung. Every test
/// here finishes in seconds, so one minute is a generous bound. Plain
/// `test()` cases keep the test runner's 30-second default.
const testWidgetsTimeout = Timeout(Duration(minutes: 1));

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
///
/// It also caps `testWidgets` at [testWidgetsTimeout].
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (binding is AutomatedTestWidgetsFlutterBinding) {
    binding.defaultTestTimeout = testWidgetsTimeout;
  }
  setUp(clearBrowserStorage);
  // No test waits for what an earlier one has left unfinished.
  setUp(OidcDefaultStore.resetTurnsForTesting);
  await testMain();
}
