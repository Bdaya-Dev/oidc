import 'dart:convert';

const _prefix = 'oidcb64.';
const _marker = '${_prefix}v1.';

/// [value] in a form that every Linux keyring gives back.
///
/// GNOME Keyring keeps a keyring without a password as a text file. A quote,
/// backslash or control character in a value is escaped in a way that it can't
/// read back, and then the whole entry is lost. `flutter_secure_storage` has one
/// entry for all values of an app, so one such value costs all of them.
String toKeyringValue(String value) =>
    '$_marker${base64Url.encode(utf8.encode(value))}';

/// [name] in a form that every Linux keyring gives back. The names are in the
/// same entry as the values, and an app chooses a part of them.
String toKeyringName(String name) =>
    name.contains(_escaped) ? toKeyringValue(name) : name;

final _escaped = RegExp(r'["\\\x00-\x1f]');

/// The value that [toKeyringValue] was given, or [stored] itself if it is one
/// that 2.x or 0.x wrote.
///
/// `null` if it is damaged or in the form of a later version. It must not be
/// taken for a token then.
String? fromKeyringValue(String stored) {
  if (!stored.startsWith(_prefix)) {
    return stored;
  }
  if (!stored.startsWith(_marker)) {
    return null;
  }
  try {
    return utf8.decode(base64Url.decode(stored.substring(_marker.length)));
  } on FormatException {
    return null;
  }
}
