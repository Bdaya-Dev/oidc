import 'dart:io' show Platform;

/// The real operating system, deliberately not `defaultTargetPlatform`, which a
/// debug build can override from the UI.
bool get isMacOSHost => Platform.isMacOS;
