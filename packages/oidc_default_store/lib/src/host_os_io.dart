import 'dart:io' show Platform;

/// True on the host OSes where the legacy and async `shared_preferences` APIs
/// read and write the same `shared_preferences.json` (Windows and Linux).
///
/// This is the real operating system, deliberately NOT
/// `defaultTargetPlatform`, which a debug build can override from the UI.
bool get hostSharesPrefsFile => Platform.isWindows || Platform.isLinux;
