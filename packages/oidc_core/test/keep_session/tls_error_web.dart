import 'package:http/http.dart' as http;

/// A failed TLS handshake as a browser reports it: like any failed request.
Never throwTlsError(Uri uri) =>
    throw http.ClientException('bad certificate', uri);
