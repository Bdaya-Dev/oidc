import 'package:http/http.dart' as http;

/// Where an attempt is before anything is heard from it. A browser does not
/// say when it has a connection.
const initialAttemptPhase = 'awaiting_headers';

/// A new client; [onConnected] is never called.
http.Client createObservedClient(void Function() onConnected) => http.Client();
