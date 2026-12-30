import 'token_file.dart';

/// Never called: a browser has the encrypted web store instead.
TokenFile openTokenFile({required bool macOsDataProtectionKeychain}) =>
    throw UnsupportedError('There is no token file in a browser.');
