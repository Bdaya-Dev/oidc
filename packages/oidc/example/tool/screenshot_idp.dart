// A throwaway OpenID provider for the screenshot workflow
// (.github/workflows/screenshots.yaml). It signs in one fixed, fictional user
// and holds no real account, token or hostname.
//
//   dart run tool/screenshot_idp.dart --port 8765 \
//     [--issuer http://127.0.0.1:8765] [--capture-shell /bin/bash --capture-script tool/capture_screenshot.sh]
//     [--failure-file <path>] [--capture-timeout <seconds>]
//
// What it does beyond a plain provider, so every platform's capture works the
// same way:
//   * GET /authorize shows a sign-in page. With a capture command, the page asks
//     for GET /capture/provider-page once it has rendered and submits itself
//     when that has answered, so the shot shows the page and lands before the
//     redirect. Without one it waits for a click.
//   * GET /capture/<name> runs the capture command with <name> and answers once
//     it has finished. The app under test calls it to ask for a screenshot of
//     the screen it is on.
//   * A capture command that fails writes its name to --failure-file, which
//     tool/run_screenshots.sh fails on.
//
// Pure Dart (dart:io + jose_plus), so it runs unchanged on every runner OS.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:jose_plus/jose_plus.dart';

/// Time for a browser sheet or tab to finish sliding in after its page loaded.
const _transition = Duration(seconds: 1);

/// The one fictional user. `.test` never resolves publicly (RFC 6761).
const _claims = <String, Object>{
  'sub': 'demo-user',
  'name': 'Demo User',
  'given_name': 'Demo',
  'family_name': 'User',
  'preferred_username': 'demo',
  'email': 'demo.user@example.test',
  'email_verified': true,
};

late Duration _captureTimeout;
late final JsonWebKey _key;
late final String _issuer;
late final List<String> _captureCommand;
late final String? _failureFile;
final _random = Random.secure();
final _codes = <String, Map<String, String>>{};
final _refreshTokens = <String>{};

String _rand() => base64Url
    .encode(List<int>.generate(24, (_) => _random.nextInt(256)))
    .replaceAll('=', '');

Future<void> main(List<String> args) async {
  String? arg(String name) {
    final i = args.indexOf('--$name');
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final port = int.parse(arg('port') ?? '8765');
  _issuer = arg('issuer') ?? 'http://127.0.0.1:$port';
  // Two arguments rather than one command line: the paths may hold spaces.
  final script = arg('capture-script');
  _captureCommand = script == null
      ? const []
      : [arg('capture-shell') ?? 'bash', script];
  _failureFile = arg('failure-file');
  _captureTimeout = Duration(
    seconds: int.parse(arg('capture-timeout') ?? '90'),
  );

  final generated = JsonWebKey.generate('RS256');
  _key = JsonWebKey.fromJson({
    ...generated.toJson(),
    'kid': 'screenshot-key',
    'use': 'sig',
    'alg': 'RS256',
  })!;

  final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  stdout.writeln('screenshot idp listening on $port as $_issuer');
  await for (final request in server) {
    unawaited(
      _handle(request).catchError((Object e, StackTrace s) {
        stderr.writeln('idp error on ${request.uri}: $e\n$s');
        try {
          request.response
            ..statusCode = 500
            ..close();
        } on Object {
          // Already closed.
        }
      }),
    );
  }
}

Future<void> _handle(HttpRequest request) async {
  final path = request.uri.path;
  request.response.headers
    ..set('Access-Control-Allow-Origin', '*')
    ..set('Access-Control-Allow-Headers', '*')
    ..set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  if (request.method == 'OPTIONS') {
    request.response.statusCode = 204;
    await request.response.close();
    return;
  }
  switch (path) {
    case '/.well-known/openid-configuration':
      return _json(request, {
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
        'token_endpoint': '$_issuer/token',
        'userinfo_endpoint': '$_issuer/userinfo',
        'jwks_uri': '$_issuer/jwks',
        'end_session_endpoint': '$_issuer/endsession',
        'response_types_supported': ['code'],
        'grant_types_supported': ['authorization_code', 'refresh_token'],
        'subject_types_supported': ['public'],
        'id_token_signing_alg_values_supported': ['RS256'],
        'code_challenge_methods_supported': ['S256'],
        'token_endpoint_auth_methods_supported': ['none'],
        'scopes_supported': ['openid', 'profile', 'email', 'offline_access'],
        'claims_supported': [..._claims.keys, 'iss', 'aud', 'exp', 'iat'],
      });
    case '/jwks':
      final pub = Map<String, dynamic>.of(_key.toJson())
        ..removeWhere(
          (k, _) => const {'d', 'p', 'q', 'dp', 'dq', 'qi'}.contains(k),
        );
      return _json(request, {
        'keys': [pub],
      });
    case '/authorize':
      return _authorize(request);
    case '/authorize/submit':
      return _submit(request);
    case '/token':
      return _token(request);
    case '/userinfo':
      return _json(request, _claims);
    case '/endsession':
      final back = request.uri.queryParameters['post_logout_redirect_uri'];
      request.response
        ..statusCode = 302
        ..headers.set('location', back ?? '$_issuer/');
      await request.response.close();
      return;
  }
  if (path.startsWith('/capture/')) {
    final name = path.substring('/capture/'.length);
    final ok = await _capture(name);
    request.response.statusCode = ok ? 200 : 500;
    request.response.write(ok ? 'captured $name' : 'capture failed');
    await request.response.close();
    return;
  }
  request.response.statusCode = 404;
  await request.response.close();
}

Future<bool> _capture(String name) async {
  if (!RegExp(r'^[a-z0-9-]+$').hasMatch(name)) return false;
  if (_captureCommand.isEmpty) {
    stdout.writeln('capture "$name": no --capture-script, skipped');
    return true;
  }
  final process = await Process.start(_captureCommand.first, [
    ..._captureCommand.skip(1),
    name,
  ]);
  final out = StringBuffer();
  for (final stream in [process.stdout, process.stderr]) {
    // Only for the log: a Windows tool writes in its code page, and bytes
    // that are not UTF-8 must not take the provider down.
    stream.transform(const Utf8Decoder(allowMalformed: true)).listen(out.write);
  }
  // The provider's page signs in only once this has answered, so a command
  // that hangs must not hold it for ever.
  var exitCode = -1;
  try {
    exitCode = await process.exitCode.timeout(_captureTimeout);
    stdout.writeln('capture "$name": exit $exitCode $out');
  } on TimeoutException {
    process.kill();
    stdout.writeln('capture "$name": no end after $_captureTimeout $out');
  }
  if (exitCode == 0) return true;
  final failureFile = _failureFile;
  if (failureFile != null) {
    File(
      failureFile,
    ).writeAsStringSync('$name ', mode: FileMode.append, flush: true);
  }
  return false;
}

Future<void> _json(HttpRequest request, Object body) async {
  request.response
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(body));
  await request.response.close();
}

Future<void> _authorize(HttpRequest request) async {
  final q = request.uri.queryParameters;
  final redirectUri = q['redirect_uri'];
  if (redirectUri == null || q['response_type'] != 'code') {
    request.response.statusCode = 400;
    request.response.write('unsupported authorization request');
    await request.response.close();
    return;
  }
  final code = _rand();
  _codes[code] = {
    'redirect_uri': redirectUri,
    'state': q['state'] ?? '',
    'nonce': q['nonce'] ?? '',
    'challenge': q['code_challenge'] ?? '',
    'scope': q['scope'] ?? 'openid',
  };
  // The page has its own picture taken, then signs in.
  final script = _captureCommand.isEmpty
      ? ''
      : '''
<script>addEventListener('load',function(){requestAnimationFrame(function(){
setTimeout(function(){fetch('/capture/provider-page').finally(function(){
document.getElementById('f').submit()})},${_transition.inMilliseconds})})});</script>''';
  final html =
      '''
<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Example sign-in</title>
<style>
body{font-family:system-ui,sans-serif;background:#f4f6fb;margin:0;display:flex;
align-items:center;justify-content:center;min-height:100vh}
main{background:#fff;border-radius:16px;padding:32px;max-width:340px;width:84%;
box-shadow:0 4px 24px rgba(0,0,0,.12);text-align:center}
h1{font-size:22px;margin:0 0 8px}p{color:#555;margin:6px 0 20px}
.user{background:#eef2ff;border-radius:10px;padding:12px;font-weight:600;margin-bottom:20px}
button{background:#3f51b5;color:#fff;border:0;border-radius:10px;padding:14px 0;
font-size:16px;width:100%}
</style></head><body><main>
<h1>Sign in</h1><p>Example identity provider</p>
<div class="user">Demo User</div>
<form method="post" action="/authorize/submit" id="f">
<input type="hidden" name="code" value="$code">
<button type="submit">Continue as Demo User</button></form>
$script
</main></body></html>''';
  request.response
    ..headers.contentType = ContentType.html
    ..write(html);
  await request.response.close();
}

Future<void> _submit(HttpRequest request) async {
  final body = await utf8.decoder.bind(request).join();
  final code = Uri.splitQueryString(body)['code'];
  final data = code == null ? null : _codes[code];
  if (data == null) {
    request.response.statusCode = 400;
    await request.response.close();
    return;
  }
  final redirect = Uri.parse(data['redirect_uri']!);
  final state = data['state']!;
  final target = redirect.replace(
    queryParameters: {
      ...redirect.queryParameters,
      'code': code,
      if (state.isNotEmpty) 'state': state,
      'iss': _issuer,
    },
  );
  request.response
    ..statusCode = 302
    ..headers.set('location', target.toString());
  await request.response.close();
}

Future<void> _token(HttpRequest request) async {
  final form = Uri.splitQueryString(await utf8.decoder.bind(request).join());
  Future<void> fail(String error) async {
    request.response.statusCode = 400;
    return _json(request, {'error': error});
  }

  var nonce = '';
  var scope = 'openid';
  if (form['grant_type'] == 'authorization_code') {
    final data = _codes.remove(form['code']);
    if (data == null) return fail('invalid_grant');
    final verifier = form['code_verifier'] ?? '';
    final expected = base64Url
        .encode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    if (data['challenge']!.isNotEmpty && data['challenge'] != expected) {
      return fail('invalid_grant');
    }
    nonce = data['nonce']!;
    scope = data['scope']!;
  } else if (form['grant_type'] == 'refresh_token') {
    if (!_refreshTokens.contains(form['refresh_token'])) {
      return fail('invalid_grant');
    }
  } else {
    return fail('unsupported_grant_type');
  }

  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final builder = JsonWebSignatureBuilder()
    ..jsonContent = {
      ..._claims,
      'iss': _issuer,
      'aud': form['client_id'] ?? 'screenshot-client',
      'iat': now,
      'exp': now + 3600,
      if (nonce.isNotEmpty) 'nonce': nonce,
    }
    ..addRecipient(_key, algorithm: 'RS256');
  final refresh = _rand();
  _refreshTokens.add(refresh);
  return _json(request, {
    'token_type': 'Bearer',
    'access_token': _rand(),
    'expires_in': 3600,
    'id_token': builder.build().toCompactSerialization(),
    if (scope.contains('offline_access')) 'refresh_token': refresh,
    'scope': scope,
  });
}
