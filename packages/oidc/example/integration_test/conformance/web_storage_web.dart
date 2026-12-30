import 'dart:js_interop';

@JS('localStorage')
external _Storage get _localStorage;

extension type _Storage(JSObject _) implements JSObject {
  external int get length;
  external String? key(int index);
  external String? getItem(String name);
  external void setItem(String name, String value);
}

/// The entries of `localStorage` whose names begin with [prefix], as they are.
Map<String, String> readLocalStorage(String prefix) => {
  for (var i = 0; i < _localStorage.length; i++)
    if (_localStorage.key(i) case final name? when name.startsWith(prefix))
      name: _localStorage.getItem(name)!,
};

/// Stores [value] in `localStorage` as it is.
void writeLocalStorage(String name, String value) =>
    _localStorage.setItem(name, value);
