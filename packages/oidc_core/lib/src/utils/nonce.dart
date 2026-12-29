import 'dart:math';

const _nonceAlphabet =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

/// Generates a random alphanumeric string for the OpenID Connect `nonce`
/// parameter (OIDC Core §3.1.2.1, §15.5.2) and for the `state` of a request.
///
/// Each of the [length] characters is drawn uniformly from the 62 letters and
/// digits, so the default 32 characters carry about 190 bits of entropy.
/// [random] defaults to [Random.secure]. Pass another source only in tests.
///
/// Throws an [ArgumentError] when [length] is not positive.
String oidcGenerateNonce({int length = 32, Random? random}) {
  if (length <= 0) {
    throw ArgumentError.value(length, 'length', 'must be positive');
  }
  final rng = random ?? Random.secure();
  return String.fromCharCodes(
    List<int>.generate(
      length,
      (_) => _nonceAlphabet.codeUnitAt(rng.nextInt(_nonceAlphabet.length)),
    ),
  );
}
