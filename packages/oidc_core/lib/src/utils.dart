import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:json_annotation/json_annotation.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/utils/stepped_timer.dart';

/// Helpers shared by the request, response and model classes in this package.
///
/// They are public so generated code can reference them. They are not meant to
/// be called from application code.
class OidcInternalUtilities {
  /// Sends [request] with [client] and returns the full response.
  ///
  /// When [client] is null, a temporary client is created for this call and
  /// closed afterwards. A client that is passed in is left open.
  static Future<http.Response> sendWithClient({
    required http.Client? client,
    required http.Request request,
  }) async {
    //
    final shouldDispose = client == null;
    final effectiveClient = client ?? http.Client();
    try {
      final res = await effectiveClient
          .send(request)
          .then(http.Response.fromStream);
      return res;
    } finally {
      if (shouldDispose) {
        effectiveClient.close();
      }
    }
  }

  /// Like `Timer(delay, onDone)`, but in a browser [delay] may also be longer
  /// than the 24.8 days that a browser timer can hold.
  static Timer startTimer(Duration delay, void Function() onDone) =>
      delay <= SteppedTimer.maxStep
      ? Timer(delay, onDone)
      : SteppedTimer(delay, onDone);

  /// Like `Timer.periodic(interval, (_) => onTick())`, with an [interval] of any
  /// length, see [startTimer].
  static Timer startPeriodicTimer(Duration interval, void Function() onTick) =>
      interval <= SteppedTimer.maxStep
      ? Timer.periodic(interval, (_) => onTick())
      : SteppedTimer(interval, onTick, repeats: true);

  /// Like `future.timeout(limit, onTimeout: onTimeout)`, with a [limit] of any
  /// length, see [startTimer].
  static Future<T> waitAtMost<T>(
    Duration limit,
    Future<T> future, {
    required FutureOr<T> Function() onTimeout,
  }) {
    final result = Completer<T>();
    final timer = startTimer(
      limit,
      () => result.complete(Future.sync(onTimeout)),
    );
    void end(void Function() complete) {
      if (timer.isActive) {
        timer.cancel();
        complete();
      }
    }

    unawaited(
      future.then<void>(
        (value) => end(() => result.complete(value)),
        onError: (Object error, StackTrace stackTrace) =>
            end(() => result.completeError(error, stackTrace)),
      ),
    );
    return result.future;
  }

  /// [url] as it may appear in a log or an exception message: scheme, host,
  /// port and path. The query and the fragment can carry tokens, `code` or
  /// `state`, and user info can carry a password, so they are left out.
  static String redactUriForLog(Uri url) {
    try {
      return Uri(
        scheme: url.scheme,
        host: url.hasAuthority ? url.host : null,
        port: url.hasPort ? url.port : null,
        path: url.path,
      ).toString();
    } on Object {
      return '<unprintable URL>';
    }
  }

  // Only whitespace ends a URL: quotes, brackets and the like reach a query
  // unencoded, so cutting there would leave the rest of it behind.
  static final _userInfo = RegExp(r'//[^ \t\r\n/?#]+@');

  static final _word = RegExp(r'[^ \t\r\n]+');
  static final RegExp _queryStart = RegExp('[?#]');
  static final _scheme = RegExp(r'[a-zA-Z0-9+.\-]:');
  static final _bareQuery = RegExp(r'[?#][\w.%\-]+=');

  // Cuts [word] at the `?` or `#` that ends a URL (something with a scheme or a
  // path), and drops a query that stands alone. Written without a single
  // pattern for the whole URL: that one took quadratic time on long words.
  static String _withoutQuery(String word) {
    if (_bareQuery.matchAsPrefix(word) != null) {
      return '';
    }
    var from = 0;
    for (final mark in _queryStart.allMatches(word)) {
      final segment = word.substring(from, mark.start);
      if (segment.contains('/') || _scheme.hasMatch(segment)) {
        return word.substring(0, mark.start);
      }
      from = mark.end;
    }
    return word;
  }

  // What is left of a query that had a raw space in it.
  static final _laterParameter = RegExp(r'&[\w.%\-]+=[^ \t\r\n]*');

  // Parameters whose value is never printed, wherever they appear. The
  // patterns use no lookbehind: Safari before 16.4 cannot build one.
  static final _secretParameter = RegExp(
    r'(^|[^\w.\-])'
    '(access_token|actor_token|assertion|auth_req_id|client_assertion|'
    'client_secret|code_challenge|code_verifier|device_code|device_secret|'
    'id_token|id_token_hint|login_hint|logout_hint|logout_token|nonce|'
    'password|refresh_token|registration_access_token|request|request_uri|'
    'response|session_state|sid|subject_token|token|user_code|username)'
    r'=[^ \t\r\n]+',
  );

  // `code` and `state` are ordinary words too, so they are hidden only where
  // they read as part of a query or a fragment.
  static final _marked = RegExp(r'([?#&])(code|state)=[^ \t\r\n]+');
  // The lookahead is optional so that a value is read only once: one that
  // failed would be retried from every `code=` inside the same word.
  static final _leading = RegExp(
    r'(^|[^\w.\-])(code|state)=[^ \t\r\n&]+(?=(&[\w.%\-]+=)?)',
  );

  // A browser's JSON parse error quotes the text it rejects.
  static final _browserJsonError = RegExp(r'SyntaxError: [\s\S]*');

  static const int _maxCleanedLength = 16 * 1024;

  /// [text] without the query, fragment and user info of any URL in it, and
  /// without the value of any parameter known to be secret. It can cut more
  /// than that, keeps only the start of a very long text, and never throws.
  static String redactUrlsInText(String text) {
    try {
      final clean = text
          .replaceAll(_browserJsonError, 'SyntaxError (text left out)')
          .replaceAll(_userInfo, '//')
          .replaceAllMapped(_word, (match) => _withoutQuery(match[0]!))
          .replaceAllMapped(
            _leading,
            // Hidden only when another parameter follows.
            (match) => match[3] == null ? match[0]! : _hidden(match),
          )
          .replaceAll(_laterParameter, '')
          .replaceAllMapped(_marked, _hidden)
          .replaceAllMapped(_secretParameter, _hidden);
      // Cut only now: cutting first could split a URL so it is not recognised.
      return clean.length <= _maxCleanedLength
          ? clean
          : '${clean.substring(0, _maxCleanedLength)}… (truncated)';
    } on Object {
      // A pattern can overflow the stack on a huge text.
      return '<text that could not be cleaned>';
    }
  }

  // The first group is what stands before the name, the second is the name.
  static String _hidden(Match match) => '${match[1]}${match[2]}=***';

  /// Runs [read], which decodes a JWT. `jose_plus` errors about a malformed one
  /// can quote the whole token, so they are wrapped in an [OidcException].
  static Future<T> readingJwt<T>(FutureOr<T> Function() read) async {
    try {
      return await read();
    } on FormatException catch (e, st) {
      throw _unreadableJwt(e, st);
      // `jose_plus` reports a malformed token this way.
      // ignore: avoid_catching_errors
    } on ArgumentError catch (e, st) {
      throw _unreadableJwt(e, st);
    }
  }

  static OidcException _unreadableJwt(Object error, StackTrace stackTrace) =>
      OidcException(
        'A JWT could not be decoded.',
        internalException: error,
        internalStackTrace: stackTrace,
      );

  /// [error] as it may be handed to a logger: the object itself when its text
  /// is safe to print, otherwise its type and a cleaned message.
  static Object? errorForLog(Object? error) {
    switch (error) {
      case null:
        return null;
      // These two print the input they reject, which can be a token.
      case FormatException(:final source, :final message) when source != null:
        return 'FormatException: ${redactUrlsInText(message)}';
      case ArgumentError(:final invalidValue, :final name, :final message)
          when invalidValue != null:
        return '${error.runtimeType}'
            '${name == null ? '' : ' ($name)'}'
            '${message == null ? '' : ': ${redactUrlsInText('$message')}'}';
      default:
        final String text;
        try {
          text = error.toString();
        } on Object {
          return '${error.runtimeType}';
        }
        final clean = redactUrlsInText(text);
        return clean == text ? error : '${error.runtimeType}: $clean';
    }
  }

  /// Converts a list of strings into a space-delimited string
  static String? joinSpaceDelimitedList(List<String>? value) {
    if (value == null || value.isEmpty) {
      return null;
    }
    return value.join(' ');
  }

  // 100 years. A longer duration overflows `Duration`, or takes a date past
  // the range of `DateTime`, which throws.
  static const int _maxDurationSeconds = 36500 * 86400;

  /// [seconds] within 100 years either way.
  static int capDurationSeconds(int seconds) =>
      seconds.clamp(-_maxDurationSeconds, _maxDurationSeconds);

  /// Whole seconds from a number or a numeric string, capped by
  /// [capDurationSeconds]. `null` for anything else.
  static int? _durationSeconds(Object? value) {
    final number = value is num ? value : num.tryParse('$value');
    if (number == null || number.isNaN) {
      return null;
    }
    return number.clamp(-_maxDurationSeconds, _maxDurationSeconds).toInt();
  }

  /// Reads the entry [p2] of [p1] as a whole number of seconds.
  ///
  /// Converts a number or a numeric string as [durationFromJson] does, and
  /// returns null for anything else, including a missing entry. Use it as a
  /// `readValue` for json fields such as `expires_in`.
  static Object? readDurationSeconds(Map<dynamic, dynamic> p1, String p2) =>
      _durationSeconds(p1[p2]);

  /// Converts a json number of seconds, or a string holding one, to a
  /// [Duration].
  ///
  /// A fraction of a second is dropped, and the result is capped by
  /// [capDurationSeconds]. Returns null for anything else, including null.
  static Duration? durationFromJson(dynamic json) {
    final seconds = _durationSeconds(json);
    return seconds == null ? null : Duration(seconds: seconds);
  }

  /// Converts [value] to a whole number of seconds, or returns null when
  /// [value] is null.
  static int? durationToJson(Duration? value) {
    return value?.inSeconds;
  }

  /// Like [splitSpaceDelimitedString], but returns null when [value] is null.
  static List<String>? splitSpaceDelimitedStringNullable(Object? value) {
    if (value == null) {
      return null;
    }
    return splitSpaceDelimitedString(value);
  }

  /// Converts a space-delimited string, or a list, to a list of strings.
  ///
  /// A null or empty string gives an empty list. A list keeps only its string
  /// elements. Throws an [ArgumentError] for any other type.
  static List<String> splitSpaceDelimitedString(Object? value) {
    if (value == null) {
      return [];
    }
    if (value is List) {
      return value.whereType<String>().toList();
    }
    if (value is String) {
      if (value.isEmpty) {
        return [];
      }
      return value.split(' ');
    }
    throw ArgumentError.value(
      value,
      'value',
      'parameter be null or List or String',
    );
  }

  /// Converts [value] to an ISO 8601 string, or returns null when [value] is
  /// null.
  static String? dateTimeToJson(DateTime? value) {
    if (value == null) {
      return null;
    }
    return value.toIso8601String();
  }

  /// Converts [rawValue] to a [DateTime].
  ///
  /// A string is parsed as ISO 8601. An integer is read as milliseconds since
  /// the epoch, in UTC. A [DateTime] is returned as it is. Throws an
  /// [ArgumentError] for any other type.
  static DateTime dateTimeFromJsonRequired(dynamic rawValue) {
    if (rawValue is String) {
      return DateTime.parse(rawValue);
    } else if (rawValue is int) {
      return DateTime.fromMillisecondsSinceEpoch(
        rawValue,
        isUtc: true,
      );
    } else if (rawValue is DateTime) {
      return rawValue;
    }
    throw ArgumentError.value(rawValue, "Value can't be converted to DateTime");
  }

  /// Like [dateTimeFromJsonRequired], but returns null when [rawValue] is null.
  static DateTime? dateTimeFromJson(dynamic rawValue) {
    if (rawValue == null) {
      return null;
    }
    return dateTimeFromJsonRequired(rawValue);
  }

  /// Tolerant parser for OPTIONAL `Uri` provider-metadata fields.
  ///
  /// Yields `null` instead of throwing on a malformed/non-string value so one
  /// bad OPTIONAL endpoint cannot abort the whole discovery parse
  /// (OIDC Discovery 1.0 §3 OPTIONAL fields / §4.3 robustness).
  ///
  /// Accepts an [Object] input (not `String`) on purpose so a non-string value
  /// no longer triggers the `as String` TypeError that the generated code would
  /// otherwise throw.
  static Uri? tryParseUri(Object? value) {
    if (value is! String) {
      return null; // also covers null and JSON numbers/objects
    }
    return Uri.tryParse(value); // never throws; null where Uri.parse would fail
  }

  /// The json converters that generated code applies to the request,
  /// response, state and error models: [OidcNumericDateConverter] and
  /// [OidcDurationSecondsConverter].
  static const commonConverters = <JsonConverter<dynamic, dynamic>>[
    OidcNumericDateConverter(),
    OidcDurationSecondsConverter(),
  ];

  /// Converts [input] to values that can be used as the query parameters of a
  /// [Uri].
  ///
  /// Entries with a null value are dropped. An [Iterable] becomes a list of
  /// strings, and any other value becomes its string form.
  static Map<String, Object> serializeQueryParameters(
    Map<String, Object?> input,
  ) {
    final result = <String, Object>{};
    for (final element in input.entries) {
      final k = element.key;
      final v = element.value;
      if (v == null) {
        continue;
      }
      if (v is Iterable) {
        result[k] = v.map((e) => e.toString()).toList();
      } else {
        result[k] = v.toString();
      }
    }
    return result;
  }
}

/// Conversions between [DateTime] and whole seconds since the epoch.
extension OidcDateTime on DateTime {
  /// The number of whole seconds since the epoch, with any fraction of a second
  /// cut off.
  int get secondsSinceEpoch => millisecondsSinceEpoch ~/ 1000;

  /// Creates a [DateTime] in the local time zone from [seconds] since the epoch.
  static DateTime fromSecondsSinceEpoch(int seconds) {
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  }
}

/// Utilities for the Oidc spec
class OidcUtils {
  /// Drops trailing empty path segments (the encoding of a terminating `/`).
  ///
  /// OIDC Discovery 1.0 §4.1 / RFC 8414 §3.1 require any terminating `/` on the
  /// issuer to be removed before composing the well-known URL. `Uri.parse(
  /// 'https://op/realm/').pathSegments == ['realm', '']`, and spreading that
  /// empty tail produced a double slash (`/realm//.well-known/...`) → a 404 on
  /// path-bearing issuers (Keycloak/IdentityServer/Zitadel pattern).
  static List<String> _trimTrailingEmptySegments(List<String> segments) {
    final out = [...segments];
    while (out.isNotEmpty && out.last.isEmpty) {
      out.removeLast();
    }
    return out;
  }

  /// RFC 3986 §3.1 `scheme = ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )`.
  static final RegExp _webFingerSchemeGrammar = RegExp(
    r'^[A-Za-z][A-Za-z0-9+\-.]*$',
  );

  /// RFC 3986 §3.2.3 `port = *DIGIT` — possibly empty, hence `*` not `+`.
  static final RegExp _webFingerPortGrammar = RegExp(r'^[0-9]*$');

  /// OIDC Discovery 1.0 §2.1.1 item 1: "User input Identifiers starting with
  /// the XRI global context symbols ('=', '@', and '!') are RESERVED.
  /// Processing of these identifiers is out of scope for this specification."
  static const _xriGlobalContextSymbols = <String>{'=', '@', '!'};

  /// Index of the first occurrence of any of [chars], or `-1`.
  static int _indexOfAny(String input, List<String> chars) {
    var result = -1;
    for (final char in chars) {
      final index = input.indexOf(char);
      if (index >= 0 && (result < 0 || index < result)) {
        result = index;
      }
    }
    return result;
  }

  /// OIDC Discovery 1.0 §2.1.2, the branch point between rule 4 ("If the user
  /// input Identifier contains an explicit scheme…") and rules 1-3 (input that
  /// "does not have an RFC 3986 scheme component").
  ///
  /// This MUST be a string-level heuristic. Dart parses `example.com:8080` as
  /// scheme `example.com` with path `8080` — a correct RFC 3986 reading of
  /// `scheme ":" path-rootless` that §2.2.3 nevertheless overrides by requiring
  /// resource `https://example.com:8080/` and host `example.com:8080`. Handing
  /// raw user input to `Uri.parse` to decide this question is therefore wrong.
  static bool _webFingerHasScheme(String input) {
    // `scheme "://" authority path-abempty` is unambiguous, but only when the
    // text before the delimiter is actually a scheme. A bare `contains('://')`
    // also fires on a scheme-less input carrying a URL in its path, query or
    // fragment -- `joe@example.com/x?next=https://elsewhere` is rule 2, not
    // rule 4 -- and host derivation then fails outright.
    final schemeSep = input.indexOf('://');
    if (schemeSep > 0 &&
        _webFingerSchemeGrammar.hasMatch(input.substring(0, schemeSep))) {
      return true;
    }
    // Per rule 1 the input is read as
    // `[userinfo "@"] host [":" port] path-abempty ["?" query] ["#" fragment]`,
    // so only the leading authority can hold a scheme delimiter.
    final authorityEnd = _indexOfAny(input, ['/', '?', '#']);
    final authority = authorityEnd < 0
        ? input
        : input.substring(0, authorityEnd);
    final colon = authority.indexOf(':');
    if (colon < 0) {
      return false;
    }
    // A digits-only tail is an RFC 3986 `port`, not a scheme — the §2.2.3
    // override. Both reference implementations (pyoidc
    // `URINormalizer.has_scheme`, panva `webfinger_normalize.hasScheme`) use
    // exactly this test.
    if (_webFingerPortGrammar.hasMatch(authority.substring(colon + 1))) {
      return false;
    }
    // Stricter than pyoidc/panva, and changes no spec example: garbage such as
    // `joe@example.com:foo` falls to rule 3, where a typed "Invalid port"
    // error beats treating `joe@example.com` as a scheme.
    return _webFingerSchemeGrammar.hasMatch(authority.substring(0, colon));
  }

  /// Parses an already-normalized resource, converting the [FormatException]
  /// Dart raises for a syntactically invalid URI into the library's typed
  /// [OidcException].
  static Uri _parseWebFingerResource(String resource) {
    try {
      return Uri.parse(resource);
    } on FormatException catch (e, st) {
      throw OidcException(
        'The normalized WebFinger resource is not a valid URI: '
        '${OidcInternalUtilities.redactUrlsInText(resource)}',
        internalException: e,
        internalStackTrace: st,
      );
    }
  }

  /// OIDC Discovery 1.0 §2.1.2 closing paragraph: "The WebFinger `[RFC7033]`
  /// Resource in this case is the resulting URI, and the WebFinger Host is the
  /// authority component."
  ///
  /// Userinfo is deliberately EXCLUDED even though RFC 3986's `authority`
  /// includes it: the Host is spliced into a request URL and an HTTP `Host:`
  /// header, so carrying `joe@` there would both be wrong and leak the
  /// userinfo into a header. pyoidc (`urlparse().hostname`) and panva (Node's
  /// `url.host`) both exclude it too.
  /// Matches a percent-triplet in the `%80`-`%FF` range, i.e. a byte of a
  /// UTF-8 sequence Dart emitted in place of the A-label it should have been.
  static final _webFingerNonAsciiPct = RegExp('%[89a-fA-F][0-9a-fA-F]');

  /// Refuses an internationalized host instead of emitting an unresolvable one.
  ///
  /// RFC 5891 requires an IDN to be converted to its ASCII A-label
  /// (`xn--mnchen-3ya.de`) before it appears in a URL or a `Host:` header.
  /// Dart does not do that: `Uri.parse('https://münchen.de/joe').host` is
  /// `m%C3%BCnchen.de`, the percent-encoded UTF-8, which no resolver can
  /// answer. IDNA is not implemented here -- it needs Punycode plus Unicode
  /// normalization, neither of which is in the SDK -- so the identifier is
  /// rejected at normalization with the reason named. A caller holding an IDN
  /// converts it and passes the A-label, which flows through untouched.
  static String _requireAsciiWebFingerHost(String host, Uri parsed) {
    final nonAscii =
        host.codeUnits.any((unit) => unit > 127) ||
        _webFingerNonAsciiPct.hasMatch(host);
    if (!nonAscii) {
      return host;
    }
    throw OidcException(
      'The WebFinger host "$host" is internationalized, and this library does '
      'not implement IDNA. Convert it to its punycode A-label first (RFC '
      '5891, e.g. "xn--mnchen-3ya.de"). Resource: ${OidcInternalUtilities.redactUriForLog(parsed)}',
    );
  }

  static String _webFingerHost(Uri parsed) {
    if (parsed.hasAuthority) {
      if (parsed.host.isEmpty) {
        throw OidcException(
          'No WebFinger Host could be derived from the resource: ${OidcInternalUtilities.redactUriForLog(parsed)}',
        );
      }
      // RFC 3986 §6.2.2.1: the host is case-insensitive, so it is case-folded
      // even though the resource itself preserves the input's case.
      final host = parsed.host.toLowerCase();
      // Dart drops the RFC 3986 §3.2.2 IP-literal brackets, and the bare form
      // is not a host: `Uri.parse('https://2001:db8::1')` throws "Invalid port
      // (at character 14)" when [getWebFingerUri] splices it back. A colon can
      // only occur inside a host as part of an IP-literal, so it is the test.
      final literal = host.contains(':') ? '[$host]' : host;
      return _requireAsciiWebFingerHost(literal, parsed) +
          (parsed.hasPort ? ':${parsed.port}' : '');
    }
    // `scheme ":" path-rootless` (acct:, mailto:, …). §2.2.4 derives host
    // `shopping.example.com` from
    // `acct:juliet%40capulet.example@shopping.example.com`, i.e. the segment
    // after the LAST '@'.
    final path = parsed.path;
    final at = path.lastIndexOf('@');
    if (at < 0) {
      throw OidcException(
        'No WebFinger Host could be derived from the resource: ${OidcInternalUtilities.redactUriForLog(parsed)}',
      );
    }
    var host = path.substring(at + 1);
    final hostEnd = _indexOfAny(host, ['/', '?']);
    if (hostEnd >= 0) {
      host = host.substring(0, hostEnd);
    }
    if (host.isEmpty) {
      throw OidcException(
        'No WebFinger Host could be derived from the resource: ${OidcInternalUtilities.redactUriForLog(parsed)}',
      );
    }
    return _requireAsciiWebFingerHost(host.toLowerCase(), parsed);
  }

  /// OpenID Connect Discovery 1.0 §2.1 Identifier Normalization: turns a raw
  /// End-User input Identifier into the RFC 7033 §4.1 `resource` and the
  /// WebFinger Host to query.
  ///
  /// Applies §2.1.2's five numbered rules IN ORDER, which is load-bearing:
  ///
  /// 1. the input is read as
  ///    `[userinfo "@"] host [":" port] path-abempty ["?" query] ["#" fragment]`;
  /// 2. userinfo + host present and scheme/path/query/port/fragment ALL absent
  ///    → the `acct` scheme is assumed, percent-encoding any `@` inside the
  ///    userinfo (RFC 7565);
  /// 3. any other scheme-less input → `https://` is prefixed;
  /// 4. an explicit scheme → NO normalization at all (case, trailing slash and
  ///    encoding are all left exactly as the user typed them);
  /// 5. only THEN is a fragment stripped.
  ///
  /// Because rule 5 runs last, `joe@example.com#frag` fails rule 2's
  /// "fragment absent" precondition and normalizes to `https://joe@example.com/`
  /// rather than `acct:joe@example.com`. pyoidc and panva strip the fragment
  /// first and disagree here; this follows the spec's literal step order.
  ///
  /// Throws [OidcException] for XRI identifiers (§2.1.1 item 1: leading `=`,
  /// `@` or `!` are RESERVED and out of scope), for an empty identifier, for a
  /// syntactically invalid URI, and when no WebFinger Host can be derived.
  static OidcWebFingerIdentifier normalizeWebFingerIdentifier(
    String identifier,
  ) {
    final input = identifier.trim();
    if (input.isEmpty) {
      throw const OidcException('The WebFinger identifier is empty.');
    }
    if (_xriGlobalContextSymbols.contains(input[0])) {
      throw OidcException(
        'XRI identifiers (starting with "=", "@" or "!") are RESERVED and '
        'out of scope for OpenID Connect Discovery: '
        '${OidcInternalUtilities.redactUrlsInText(input)}',
      );
    }

    final hasScheme = _webFingerHasScheme(input);
    final authorityEnd = _indexOfAny(input, ['/', '?', '#']);
    final authority = authorityEnd < 0
        ? input
        : input.substring(0, authorityEnd);
    // Non-empty ⇒ a path, query or fragment component is present, which defeats
    // rule 2's precondition.
    final rest = authorityEnd < 0 ? '' : input.substring(authorityEnd);

    final lastAt = authority.lastIndexOf('@');
    final hasUserinfo = lastAt > 0;
    final hostPart = hasUserinfo ? authority.substring(lastAt + 1) : authority;

    String resource;
    final acctAssumed =
        !hasScheme &&
        hasUserinfo &&
        hostPart.isNotEmpty &&
        !hostPart.contains(':') &&
        rest.isEmpty;

    if (hasScheme) {
      // Rule 4: "no input normalization is performed". `http://` stays
      // `http://` — the resource is an identifier, never a fetch target; the
      // WebFinger request itself is still HTTPS (RFC 7033 §4.2).
      resource = input;
    } else if (acctAssumed) {
      // Rule 2 + RFC 7565: encode ONLY the literal '@'. Running
      // `Uri.encodeComponent` here would turn an already-encoded `%40` into
      // `%2540`; encoding just the delimiter keeps the step idempotent.
      final userinfo = authority.substring(0, lastAt).replaceAll('@', '%40');
      resource = '${OidcConstants_WebFinger.acctScheme}:$userinfo@$hostPart';
    } else {
      // Rule 3: pure string prefixing, so the input's case survives. Building
      // this through `Uri` instead would silently lower-case the host.
      resource = '${OidcConstants_WebFinger.httpsScheme}://$input';
    }

    // Rule 5: "If the resulting URI contains a fragment component, it MUST be
    // stripped off, together with the fragment delimiter character '#'."
    final hash = resource.indexOf('#');
    if (hash >= 0) {
      resource = resource.substring(0, hash);
    }

    var parsed = _parseWebFingerResource(resource);

    // RFC 3986 §6.2.3 scheme-based normalization: an empty path in an http(s)
    // URI is equivalent to "/". §2.2.3's table — the only authoritative rule-3
    // output in the document — reads `https://example.com:8080/`, which literal
    // prefixing does not produce and Dart does not add on its own. Applied ONLY
    // to the rule-3 branch: rule 4's own examples (`https://example.com`) show
    // no trailing slash and rule 4 forbids normalization outright.
    if (!hasScheme && !acctAssumed && parsed.path.isEmpty) {
      final query = resource.indexOf('?');
      resource = query < 0
          ? '$resource/'
          : '${resource.substring(0, query)}/${resource.substring(query)}';
      // Re-parsed purely to keep [parsed] and [resource] in sync; the inserted
      // slash does not affect the authority the Host is taken from.
      parsed = _parseWebFingerResource(resource);
    }

    return OidcWebFingerIdentifier(
      resource: resource,
      host: _webFingerHost(parsed),
    );
  }

  /// Builds the RFC 7033 §4/§4.1 WebFinger request URL:
  /// `https://{host}/.well-known/webfinger?resource=...&rel=...`.
  ///
  /// The scheme is always `https` (RFC 7033 §4.2: "A client MUST query the
  /// WebFinger resource using HTTPS only"; §9.1: "clients MUST NOT issue
  /// queries over a non-secure connection"), regardless of [resource]'s own
  /// scheme. [rel] may carry several values; each is emitted as its own `rel`
  /// parameter (§4.3: "The 'rel' parameter MAY be included multiple times").
  /// Pass `const []` to omit `rel` entirely. Throws [OidcException] when [host]
  /// yields no authority.
  ///
  /// [host] is NOT sent as a query parameter: OIDC Discovery §2 lists it as a
  /// WebFinger parameter, but every §2.2.x example conveys it as the request
  /// URL's authority (and thus the HTTP `Host` header).
  static Uri getWebFingerUri({
    required String host,
    required String resource,
    List<String> rel = const [OidcConstants_WebFinger.relOpenIdIssuer],
  }) {
    // The dartdoc promises [OidcException]; without this, a host Dart refuses
    // to parse (an unbracketed IPv6 literal, a non-numeric port) escapes as a
    // raw FormatException and bypasses the typed-error contract that
    // [_parseWebFingerResource] exists to uphold.
    final Uri base;
    try {
      base = Uri.parse('${OidcConstants_WebFinger.httpsScheme}://$host');
    } on FormatException catch (e, st) {
      throw OidcException(
        'The WebFinger host is not a valid authority: "$host"',
        internalException: e,
        internalStackTrace: st,
      );
    }
    if (base.host.isEmpty) {
      throw OidcException(
        'The WebFinger host does not yield an authority: "$host"',
      );
    }
    // Built by hand rather than with `queryParameters:`, which applies
    // application/x-www-form-urlencoded and emits U+0020 as `+`. RFC 7033 §4.1
    // wants an RFC 3986 query, where a space is `%20`; `Uri.encodeComponent`
    // gives that and `Uri.encodeQueryComponent` does not.
    final encodedResource = Uri.encodeComponent(resource);
    final query = [
      '${OidcConstants_WebFinger.resource}=$encodedResource',
      for (final value in rel)
        '${OidcConstants_WebFinger.rel}=${Uri.encodeComponent(value)}',
    ].join('&');
    return base.replace(
      pathSegments: OidcConstants_WebFinger.wellKnownPathSegments,
      query: query,
    );
  }

  /// Takes a base issuer Url and APPENDS `/.well-known/openid-configuration`
  /// (OpenID Connect Discovery 1.0 §4.1), stripping any terminating slash first.
  static Uri getOpenIdConfigWellKnownUri(Uri base) {
    return base.replace(
      pathSegments: [
        ..._trimTrailingEmptySegments(base.pathSegments),
        '.well-known',
        'openid-configuration',
      ],
    );
  }

  /// Takes a base issuer Url and INSERTS `/.well-known/oauth-authorization-server`
  /// BEFORE the path (RFC 8414 §3.1 — the OPPOSITE layout to OIDC §4.1):
  /// `https://op/issuer1` → `https://op/.well-known/oauth-authorization-server/issuer1`.
  static Uri getOAuthAuthServerWellKnownUri(Uri base) {
    return base.replace(
      pathSegments: [
        '.well-known',
        'oauth-authorization-server',
        ..._trimTrailingEmptySegments(base.pathSegments),
      ],
    );
  }

  /// The inverse of [getOpenIdConfigWellKnownUri]: given an OIDC §4.1
  /// `.well-known/openid-configuration` URL, recovers the issuer it was built
  /// from by dropping the trailing `['.well-known','openid-configuration']`
  /// path segments (and clearing query/fragment).
  ///
  /// Returns `null` when [wellKnown] does not end with those two segments
  /// (e.g. an RFC 8414 insert-layout URL), so callers can detect that the
  /// issuer could not be derived. A query-carrying well-known URL with the
  /// standard path layout (e.g. an Entra `?appid=` form) IS inverted: the
  /// query and fragment are dropped from the derived issuer, and any
  /// downstream mismatch is caught by [issuersAreIdentical].
  static Uri? getIssuerFromOpenIdConfigWellKnownUri(Uri wellKnown) {
    final segments = wellKnown.pathSegments;
    if (segments.length < 2 ||
        segments[segments.length - 2] != '.well-known' ||
        segments[segments.length - 1] != 'openid-configuration') {
      return null;
    }
    // NOTE: `wellKnown.replace(query: null, fragment: null)` would NOT clear
    // an existing query/fragment — `Uri.replace`'s `null` means "keep the
    // current value", not "clear it" (and `query: ''` would instead leave a
    // dangling `?`). Building a fresh [Uri] from components is the only way
    // to genuinely omit them.
    return Uri(
      scheme: wellKnown.scheme,
      userInfo: wellKnown.userInfo.isEmpty ? null : wellKnown.userInfo,
      host: wellKnown.host,
      port: wellKnown.hasPort ? wellKnown.port : null,
      pathSegments: segments.sublist(0, segments.length - 2),
    );
  }

  /// Recovers the issuer a discovery URL was built from, for either layout:
  ///
  /// - OIDC Discovery 1.0 §4.1 (suffix): `https://op/a/.well-known/openid-configuration`
  ///   → `https://op/a` (see [getIssuerFromOpenIdConfigWellKnownUri]);
  /// - RFC 8414 §3.1 (insert): `https://as/.well-known/oauth-authorization-server/a`
  ///   → `https://as/a`.
  ///
  /// Returns `null` for any other shape (a custom discovery URL), where the
  /// issuer cannot be derived and must be supplied explicitly.
  ///
  /// Both layouts strip a terminating `/` from the issuer before building the
  /// URL, so the result never ends in `/` even when the issuer did; see
  /// [discoveryIssuerMatches].
  static Uri? getIssuerFromWellKnownUri(Uri wellKnown) {
    final oidc = getIssuerFromOpenIdConfigWellKnownUri(wellKnown);
    if (oidc != null) {
      return oidc;
    }
    final segments = wellKnown.pathSegments;
    if (segments.length < 2 ||
        segments[0] != '.well-known' ||
        segments[1] != 'oauth-authorization-server') {
      return null;
    }
    return Uri(
      scheme: wellKnown.scheme,
      userInfo: wellKnown.userInfo.isEmpty ? null : wellKnown.userInfo,
      host: wellKnown.host,
      port: wellKnown.hasPort ? wellKnown.port : null,
      pathSegments: segments.sublist(2),
    );
  }

  /// The literal placeholder Microsoft Entra ID advertises as the tenant
  /// segment of its multi-tenant (`common` / `organizations`) discovery
  /// `issuer`, e.g. `https://login.microsoftonline.com/{tenantid}/v2.0`.
  /// (`consumers` serves the concrete MSA tenant issuer instead.)
  static const entraTenantIdPlaceholder = '{tenantid}';

  /// Whether a raw (still percent-encoded) path [segment] is
  /// [entraTenantIdPlaceholder]. `Uri` encodes the braces as `%7B`/`%7D`.
  /// Compared without decoding, so a malformed escape (e.g. `%FF`) is simply
  /// "not the placeholder" rather than a [FormatException].
  static bool _isEntraTenantIdPlaceholder(String segment) {
    final s = segment.toLowerCase();
    return s == entraTenantIdPlaceholder || s == '%7btenantid%7d';
  }

  /// Decides whether a discovery document's [actual] `issuer` is acceptable for
  /// the [expected] issuer (OIDC Discovery 1.0 §4.3 / RFC 8414 §3.3).
  ///
  /// [issuersAreIdentical] always matches. Beyond that, exactly two cases are
  /// accepted, both because the spec's "identical" is checked against
  /// something the RP does not actually have:
  ///
  /// - **[expectedWasDerived] and [actual] adds only a terminating `/`.** When
  ///   [expected] was recovered from the well-known URL (see
  ///   [getIssuerFromWellKnownUri]) rather than configured, the original
  ///   issuer's trailing slash is gone: §4.1 and RFC 8414 §3.1 both remove it
  ///   before building the URL, so `X` and `X/` share one URL. Both are
  ///   consistent with that URL; anything longer (`X/more`) is not. An explicit
  ///   expected issuer gets no such leeway.
  /// - **[actual] is a Microsoft Entra ID multi-tenant template.** A path
  ///   segment equal to [entraTenantIdPlaceholder] in [actual] matches any one
  ///   non-empty segment of [expected] at the same position; every other
  ///   component must still be identical. This keeps the
  ///   `expectedIssuer: https://login.microsoftonline.com/<tenant>/v2.0` setup
  ///   from #389 working against the templated document Entra serves.
  static bool discoveryIssuerMatches(
    Uri expected,
    Uri actual, {
    bool expectedWasDerived = false,
  }) {
    if (issuersAreIdentical(expected, actual)) {
      return true;
    }
    if (expected.hasQuery ||
        expected.hasFragment ||
        actual.hasQuery ||
        actual.hasFragment) {
      return false;
    }
    String origin(Uri u) => Uri(
      scheme: u.scheme.toLowerCase(),
      userInfo: u.userInfo.isEmpty ? null : u.userInfo,
      host: u.host.toLowerCase(),
      port: u.hasPort ? u.port : null,
    ).toString();
    if (origin(expected) != origin(actual)) {
      return false;
    }
    final expectedPath = expected.path;
    var actualPath = actual.path;
    if (expectedWasDerived &&
        actualPath.endsWith('/') &&
        !expectedPath.endsWith('/')) {
      actualPath = actualPath.substring(0, actualPath.length - 1);
    }
    if (actualPath == expectedPath) {
      return true;
    }
    final e = expectedPath.split('/');
    final a = actualPath.split('/');
    if (e.length != a.length) {
      return false;
    }
    // Paths differ (checked above), so a full pass means a placeholder
    // segment absorbed the difference.
    for (var i = 0; i < e.length; i++) {
      if (e[i] == a[i]) {
        continue;
      }
      if (_isEntraTenantIdPlaceholder(a[i]) && e[i].isNotEmpty) {
        continue;
      }
      return false;
    }
    return true;
  }

  /// OIDC Discovery 1.0 §4.3 / RFC 8414 §3.3: the discovery document's `issuer`
  /// MUST be identical to the issuer used to fetch it (mix-up defense). Compares
  /// by simple string equality, case-folding ONLY scheme + host (a genuine path
  /// difference, including a trailing slash, is a real mismatch and stays
  /// significant — do NOT normalize it away).
  static bool issuersAreIdentical(Uri expected, Uri actual) {
    String norm(Uri u) => u
        .replace(scheme: u.scheme.toLowerCase(), host: u.host.toLowerCase())
        .toString();
    return norm(expected) == norm(actual);
  }

  /// Whether the authorization response to a request with
  /// [requestParameters] arrives in the redirect URI's fragment rather than
  /// its query string or a POST body.
  ///
  /// A loopback redirect listener needs this: the browser never sends a
  /// fragment to the server, so a fragment response is lost unless the
  /// listener serves a page that relays it.
  ///
  /// - An explicit `response_mode` decides: `fragment` and `fragment.jwt`
  ///   use the fragment; `query`, `form_post`, their `.jwt` forms and any
  ///   other mode do not.
  /// - `jwt` (JARM, section 2.3.4) and a missing `response_mode` follow the
  ///   response type's default (OAuth 2.0 Multiple Response Type Encoding
  ///   Practices, sections 2.1, 4 and 5): `code` and `none` use the query,
  ///   every other type uses the fragment.
  ///
  /// `response_type` may be a space-delimited string or a list.
  static bool responseArrivesInFragment(
    Map<String, dynamic> requestParameters,
  ) {
    final mode = requestParameters[OidcConstants_AuthParameters.responseMode];
    if (mode is String &&
        mode.isNotEmpty &&
        mode != OidcConstants_AuthorizeRequest_ResponseMode.jwt) {
      return mode == OidcConstants_AuthorizeRequest_ResponseMode.fragment ||
          mode == OidcConstants_AuthorizeRequest_ResponseMode.fragmentJwt;
    }
    final rawType =
        requestParameters[OidcConstants_AuthParameters.responseType];
    final types = switch (rawType) {
      final String s => s.split(RegExp(r'\s+')),
      final List<dynamic> l => l.map((e) => e.toString()),
      _ => const <String>[],
    }.where((e) => e.isNotEmpty).toSet();
    if (types.isEmpty) {
      return false;
    }
    // `code` alone and `none` alone default to the query.
    return !(types.length == 1 &&
        (types.contains(
              OidcConstants_AuthorizationEndpoint_ResponseType.code,
            ) ||
            types.contains(
              OidcConstants_AuthorizationEndpoint_ResponseType.none,
            )));
  }
}
