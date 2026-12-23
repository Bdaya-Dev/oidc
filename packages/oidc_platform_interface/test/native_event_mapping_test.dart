import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

void main() {
  group('Android events that report an ignored option', () {
    test('optionIgnoredOnAuthTab is a warning carrying the option name', () {
      final e = OidcNativeBrowserEvent.fromMap(const {
        'type': 'optionIgnoredOnAuthTab',
        'option': 'showTitle',
        'flowId': '3',
        'timestampMs': 2000,
      });
      expect(e, isA<OidcBrowserNativeWarningEvent>());
      final w = e! as OidcBrowserNativeWarningEvent;
      expect(w.code, 'optionIgnoredOnAuthTab');
      expect(w.details, {'option': 'showTitle'});
      expect(w.flowId, '3');
      expect(w.at, DateTime.fromMillisecondsSinceEpoch(2000));
    });

    test('rawIntentExtraSkipped is a warning carrying the key and type', () {
      final w = OidcNativeBrowserEvent.fromMap(const {
        'type': 'rawIntentExtraSkipped',
        'key': 'x',
        'valueType': 'Double',
      })! as OidcBrowserNativeWarningEvent;
      expect(w.code, 'rawIntentExtraSkipped');
      expect(w.details, {'key': 'x', 'valueType': 'Double'});
    });

    test('withOwner keeps the warning details', () {
      final w = OidcNativeBrowserEvent.fromMap(const {
        'type': 'optionIgnoredOnAuthTab',
        'option': 'shareState',
      })!
          .withOwner('owner-1') as OidcBrowserNativeWarningEvent;
      expect(w.ownerId, 'owner-1');
      expect(w.details, {'option': 'shareState'});
    });

    test('a plain warning keeps its extra payload too', () {
      final w = OidcNativeBrowserEvent.fromMap(const {
        'type': 'warning',
        'code': 'deferredCancelExpired',
        'waitedMs': 40,
      })! as OidcBrowserNativeWarningEvent;
      expect(w.code, 'deferredCancelExpired');
      expect(w.details, {'waitedMs': 40});
    });
  });

  test('fromMap maps every event type the Android plugin emits', () {
    final source = File(
      '../oidc_android/android/src/main/kotlin/com/bdayadev/oidc/OidcPlugin.kt',
    ).readAsStringSync();
    final types = <String>{
      for (final m in RegExp(r'\bemit\(\s*"(\w+)"').allMatches(source))
        m.group(1)!,
      // finishWithError(code, message, event): the third argument is emitted.
      for (final m in RegExp(
        r'finishWithError\(\s*"[^"]+",\s*"[^"]*",\s*(?:event = )?"(\w+)"',
      ).allMatches(source))
        m.group(1)!,
    };
    // A scan that finds nothing would pass vacuously.
    expect(
      types,
      containsAll(<String>['opening', 'opened', 'cancelled', 'failed']),
      reason: 'the scan of OidcPlugin.kt found too few emit("...") literals',
    );
    final unmapped = [
      for (final t in types)
        if (OidcNativeBrowserEvent.fromMap({'type': t}) == null) t,
    ];
    expect(
      unmapped,
      isEmpty,
      reason: 'OidcNativeBrowserEvent.fromMap drops these native event types, '
          'so apps never see them',
    );
  });
}
