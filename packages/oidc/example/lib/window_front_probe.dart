// The app of tool/window_front_probe/measure.ps1. The script tells it over
// HTTP what to do, and looks at the windows itself.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:oidc/oidc.dart';

final _user32 = DynamicLibrary.open('user32.dll');

final _setForegroundWindow = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'SetForegroundWindow',
    );

final _setWindowPos = _user32
    .lookupFunction<
      Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
      int Function(int, int, int, int, int, int, int)
    >('SetWindowPos');

final _getForegroundWindow = _user32
    .lookupFunction<IntPtr Function(), int Function()>('GetForegroundWindow');

final _flashWindowEx = _user32
    .lookupFunction<
      Int32 Function(Pointer<_FlashInfo>),
      int Function(Pointer<_FlashInfo>)
    >('FlashWindowEx');

final _localAlloc = DynamicLibrary.open('kernel32.dll')
    .lookupFunction<
      Pointer<_FlashInfo> Function(Uint32, IntPtr),
      Pointer<_FlashInfo> Function(int, int)
    >('LocalAlloc');

final class _FlashInfo extends Struct {
  @Uint32()
  external int size;
  @IntPtr()
  external int window;
  @Uint32()
  external int flags;
  @Uint32()
  external int count;
  @Uint32()
  external int timeout;
}

const _noSizeNoMoveNoActivate = 0x0001 | 0x0002 | 0x0010;
const _topmost = -1;
const _notTopmost = -2;

int _setOrder(int window, int after) =>
    _setWindowPos(window, after, 0, 0, 0, 0, _noSizeNoMoveNoActivate);

Future<OidcAuthorizeResponse?>? _signIn;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ColoredBox(color: Color(0xFF2E7D32)));
  final server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    int.parse(Platform.environment['PROBE_PORT']!),
  );
  await for (final request in server) {
    Object? answer;
    try {
      answer = await _handle(request.uri);
    } on Object catch (e) {
      answer = {'error': '$e'};
    }
    request.response
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(answer));
    await request.response.close();
  }
}

Future<Object?> _handle(Uri uri) async {
  int number(String name) => int.parse(uri.queryParameters[name]!);
  switch (uri.path) {
    case '/ready':
      return {'result': true};

    // The steps one by one. `raise` and `flash` are what the plugin can do when
    // Windows refuses the focus.
    case '/steps':
      final window = number('window');
      final result = _setForegroundWindow(window);
      final hasFocus = _getForegroundWindow() == window;
      if (number('raise') == 1) {
        _setOrder(window, _topmost);
        _setOrder(window, _notTopmost);
      }
      final flags = number('flash');
      if (flags != 0) {
        const zeroed = 0x0040;
        final info = _localAlloc(zeroed, sizeOf<_FlashInfo>());
        info.ref
          ..size = sizeOf<_FlashInfo>()
          ..window = window
          ..flags = flags
          ..count = 3;
        _flashWindowEx(info);
      }
      return {
        'result': {'returned': result, 'has_focus_at_once': hasFocus},
      };

    case '/plugin':
      return {
        'result': await const MethodChannel(
          'com.bdayadev.oidc/windows',
        ).invokeMethod<bool>('bringAppToFront'),
      };

    case '/always-on-top':
      return {
        'result': _setOrder(
          number('window'),
          number('on') == 1 ? _topmost : _notTopmost,
        ),
      };

    // Starts a sign-in and returns the address the browser has to call.
    case '/sign-in':
      final address = Completer<Uri>();
      _signIn = OidcPlatform.instance.getAuthorizationResponse(
        OidcProviderMetadata.fromJson(const {
          'issuer': 'https://op.example.com',
          'authorization_endpoint': 'https://op.example.com/authorize',
        }),
        OidcAuthorizeRequest(
          clientId: 'probe',
          redirectUri: Uri.parse('http://127.0.0.1:0/cb'),
          responseType: const ['code'],
          scope: const ['openid'],
          state: 'probe',
        ),
        OidcPlatformSpecificOptions(
          windows: OidcPlatformSpecificOptions_Native(
            launchUrl: (url) async {
              address.complete(Uri.parse(url.queryParameters['redirect_uri']!));
              return true;
            },
          ),
        ),
        const {},
      );
      final redirect = await address.future.timeout(
        const Duration(seconds: 10),
      );
      return {'result': '${redirect.replace(query: 'code=probe&state=probe')}'};

    case '/signed-in':
      final response = await _signIn!.timeout(const Duration(seconds: 10));
      return {'result': response?.code == 'probe'};
  }
  throw ArgumentError.value(uri.path);
}
