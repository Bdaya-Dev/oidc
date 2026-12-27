import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

final _epoch = DateTime.fromMillisecondsSinceEpoch(0);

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

    test('details cannot be mutated, and a withOwner copy equals it', () {
      final w = OidcNativeBrowserEvent.fromMap(const {
        'type': 'optionIgnoredOnAuthTab',
        'option': 'shareState',
      })! as OidcBrowserNativeWarningEvent;
      expect(() => w.details['option'] = 'x', throwsUnsupportedError);
      expect(() => w.details['new'] = 'x', throwsUnsupportedError);
      final copy = w.withOwner('o') as OidcBrowserNativeWarningEvent;
      expect(copy.details, equals(w.details));
      expect(() => copy.details['option'] = 'x', throwsUnsupportedError);
      expect(w.details, {'option': 'shareState'});
    });

    test('a withOwner copy is independent of a mutable source map', () {
      final source = <String, Object?>{'option': 'shareState'};
      final original = OidcBrowserNativeWarningEvent(
        at: DateTime(2026),
        code: 'optionIgnoredOnAuthTab',
        details: source,
      );
      final copy = original.withOwner('o') as OidcBrowserNativeWarningEvent;
      source['option'] = 'changed';
      expect(copy.details, {'option': 'shareState'});
      expect(() => copy.details['x'] = 1, throwsUnsupportedError);
    });

    test('the default details is empty and unmodifiable', () {
      final e = OidcBrowserNativeWarningEvent(
        at: _epoch,
        code: 'c',
      );
      expect(e.details, isEmpty);
      expect(() => e.details['x'] = 1, throwsUnsupportedError);
    });

    test("oidc_darwin's sheetSeen keeps its class and via", () {
      final w = OidcNativeBrowserEvent.fromMap(const {
        'type': 'warning',
        'flowId': '3',
        'timestampMs': 0,
        'code': 'sheetSeen',
        'class': 'SFAuthenticationViewController',
        'via': 'retire',
      })! as OidcBrowserNativeWarningEvent;
      expect(w.code, 'sheetSeen');
      expect(w.flowId, '3');
      expect(w.details, {
        'class': 'SFAuthenticationViewController',
        'via': 'retire',
      });
    });

    test('a plain warning keeps its extra payload too', () {
      final w = OidcNativeBrowserEvent.fromMap(const {
        'type': 'warning',
        'code': 'deferredCancelTimedOut',
        'waitedMs': 40,
      })! as OidcBrowserNativeWarningEvent;
      expect(w.code, 'deferredCancelTimedOut');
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
