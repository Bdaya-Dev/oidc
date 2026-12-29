import 'token_file.dart';

/// Always false where there is no `dart:io`.
bool get usesWindowsTokenFile => false;

/// Never called, because [usesWindowsTokenFile] is false.
TokenFile openWindowsTokenFile() =>
    throw UnsupportedError('There is no Windows token file here.');
