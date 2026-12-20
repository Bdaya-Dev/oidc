import 'package:web/web.dart' as web;

/// Empties the page's `localStorage` and `sessionStorage`.
///
/// `flutter test --platform chrome` loads every test file of a package into the
/// same page, one after another and in a run-dependent order, so state a file
/// leaves behind is seen by whichever file runs next.
void clearBrowserStorage() {
  web.window.localStorage.clear();
  web.window.sessionStorage.clear();
}
