import 'package:oidc_default_store/src/html_stub.dart'
    if (dart.library.js_interop) 'package:oidc_default_store/src/html_web.dart'
    as html;

/// Simulates two browser tabs of one origin inside a single test page.
///
/// `localStorage` is shared by every tab of an origin, so all tabs use the
/// page's one `localStorage`. `sessionStorage` is private to a tab, so each
/// [Tab] keeps its own copy and [Tab.activate] swaps it into
/// `window.sessionStorage`.
class Tab {
  /// Opens a new tab. Its `sessionStorage` starts empty.
  Tab();

  final Map<String, String> _session = {};

  static Tab? _active;

  /// Starts a test from a blank origin: no tab, empty storage.
  static void reset() {
    _active = null;
    html.window.localStorage.clear();
    html.window.sessionStorage.clear();
  }

  /// Makes this tab the one the stores under test see: the previously active
  /// tab's `sessionStorage` is saved and this tab's is loaded.
  void activate() {
    final previous = _active;
    if (identical(previous, this)) {
      return;
    }
    previous?._saveSession();
    html.window.sessionStorage.clear();
    for (final entry in _session.entries) {
      html.window.sessionStorage.setItem(entry.key, entry.value);
    }
    _active = this;
  }

  /// Closes the tab: its `sessionStorage` is discarded.
  void close() {
    if (identical(_active, this)) {
      html.window.sessionStorage.clear();
      _active = null;
    }
    _session.clear();
  }

  void _saveSession() {
    _session.clear();
    final storage = html.window.sessionStorage;
    for (var i = 0; i < storage.length; i++) {
      final key = storage.key(i)!;
      _session[key] = storage.getItem(key)!;
    }
  }
}
