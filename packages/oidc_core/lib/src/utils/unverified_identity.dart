// Who a stored session belongs to, for removing local data only. Not exported.

import 'dart:convert';

/// The `sub` and `iss` of the ID token in [rawToken], a stored token as JSON,
/// without verifying it. Both are null when they can't be read; this never
/// throws.
({String? subject, Uri? issuer}) oidcUnverifiedIdentity(String rawToken) {
  try {
    final token = jsonDecode(rawToken) as Map<String, dynamic>;
    final payload = (token['id_token'] as String).split('.')[1];
    final claims =
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(payload))))
            as Map<String, dynamic>;
    final subject = claims['sub'];
    final issuer = claims['iss'];
    return (
      subject: subject is String ? subject : null,
      // A Uri like the verified claim, so that both compare equal.
      issuer: issuer is String ? Uri.tryParse(issuer) : null,
    );
  } on Object {
    return (subject: null, issuer: null);
  }
}
