/// Only the web has a `localStorage`.
Map<String, String> readLocalStorage(String prefix) =>
    throw UnsupportedError('no localStorage here');

/// Only the web has a `localStorage`.
void writeLocalStorage(String name, String value) =>
    throw UnsupportedError('no localStorage here');
