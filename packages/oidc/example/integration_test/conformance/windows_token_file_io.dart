import 'dart:convert';
import 'dart:io';

import 'package:oidc/oidc.dart';
// ignore: implementation_imports
import 'package:oidc_default_store/src/open_token_file_io.dart';
import 'package:path_provider/path_provider.dart';

/// What is wrong with the file in which the default store keeps tokens on
/// Windows, right after a sign-in of [manager] that got [token]. Nothing on
/// other systems, which have no such file.
///
/// The result never quotes a token: it ends up in the public CI log.
Future<List<String>> windowsTokenFileProblems(
  OidcUserManager manager,
  OidcToken token,
) async {
  if (!Platform.isWindows) return const [];
  final folder = await getApplicationSupportDirectory();
  final file = File('${folder.path}\\oidc_default_store.dat');
  if (!file.existsSync()) return ['the token file is missing'];
  final tokens = {
    'access token': token.accessToken,
    'refresh token': token.refreshToken,
    'ID token': token.idToken,
  };
  // latin1 gives every byte a character, so it can't fail on encrypted data.
  final onDisk = latin1.decode(await file.readAsBytes());
  final readable = [
    for (final MapEntry(key: name, :value) in tokens.entries)
      if (value != null && onDisk.contains(value))
        'the $name is readable in the token file',
  ];
  if (readable.isNotEmpty) return readable;
  // Without this, a file that never got the tokens would pass.
  final stored = await openWindowsTokenFile().read();
  return [
    if (tokens['access token'] == null) 'the sign-in got no access token',
    for (final MapEntry(key: name, :value) in tokens.entries)
      if (value != null && !stored.values.any((v) => v.contains(value)))
        'the $name is not stored in the token file',
  ];
}
