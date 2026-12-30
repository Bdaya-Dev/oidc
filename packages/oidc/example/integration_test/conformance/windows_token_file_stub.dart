import 'package:oidc/oidc.dart';

/// A browser has no token file.
Future<List<String>> windowsTokenFileProblems(
  OidcUserManager manager,
  OidcToken token,
) async => const [];
