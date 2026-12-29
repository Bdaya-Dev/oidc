import 'dart:convert';

import 'package:oidc_core/oidc_core.dart';

/// Whether [token] was created after [other]. Both are stored values of
/// [OidcConstants_Store.currentToken].
///
/// Null if one of them has no readable creation time, or if both have the same.
bool? isNewerToken(String token, String other) {
  final created = _creationTime(token);
  final otherCreated = _creationTime(other);
  if (created == null ||
      otherCreated == null ||
      created.isAtSameMomentAs(otherCreated)) {
    return null;
  }
  return created.isAfter(otherCreated);
}

DateTime? _creationTime(String token) {
  try {
    if (jsonDecode(token) case {
      OidcConstants_Store.expiresInReferenceDate: final String date,
    }) {
      return DateTime.tryParse(date);
    }
  } on FormatException {
    // Not JSON.
  }
  return null;
}
