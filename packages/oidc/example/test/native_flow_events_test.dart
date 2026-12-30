@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

import '../integration_test/native_flow_events.dart';

final _at = DateTime.utc(2026);

OidcNativeBrowserEvent _opening(String id) =>
    OidcBrowserOpeningEvent(at: _at, flowId: id);

OidcNativeBrowserEvent _opened(
  String id, {
  OidcNativeSessionType type = OidcNativeSessionType.ephemeral,
  OidcRedirectCaptureMode mode =
      OidcRedirectCaptureMode.asWebAuthenticationSession,
}) => OidcBrowserOpenedEvent(
  at: _at,
  flowId: id,
  sessionType: type,
  captureMode: mode,
);

OidcNativeBrowserEvent _redirect(
  String id, {
  String scheme = 'com.example',
  bool hasCode = true,
  bool hasState = true,
  bool hasError = false,
}) => OidcBrowserRedirectReceivedEvent(
  at: _at,
  flowId: id,
  scheme: scheme,
  hasCode: hasCode,
  hasState: hasState,
  hasError: hasError,
);

OidcNativeBrowserEvent _cancelled(String id) =>
    OidcBrowserFlowCancelledEvent(at: _at, flowId: id);

OidcNativeBrowserEvent _timedOut(String id) => OidcNativeBrowserEvent.fromMap({
  'type': 'timeout',
  'flowId': id,
  'afterSeconds': 3,
})!;

OidcNativeBrowserEvent _failed(String id) => OidcBrowserFlowFailedEvent(
  at: _at,
  flowId: id,
  error: const OidcNativeError(kind: OidcNativeErrorKind.platformError),
);

OidcNativeBrowserEvent _warning(
  String id,
  String code, [
  Map<String, Object?> details = const {},
]) => OidcBrowserNativeWarningEvent(
  at: _at,
  flowId: id,
  code: code,
  details: details,
);

OidcNativeBrowserEvent _sheetSeen(
  String id, [
  String cls = 'SFAuthenticationViewController',
]) => _warning(id, 'sheetSeen', {'class': cls});

OidcNativeBrowserEvent _settled(String id) =>
    _warning(id, 'settled', {'waitedMs': 40, 'capped': false});

const _code = ExpectedRedirect(scheme: 'com.example', hasCode: true);

List<String> _check(
  List<OidcNativeBrowserEvent> events, {
  FlowEnd end = FlowEnd.redirect,
  OidcNativeSessionType sessionType = OidcNativeSessionType.ephemeral,
  ExpectedRedirect? redirect = _code,
  bool? queued,
  bool observesSheets = true,
}) => flowEventProblems(
  events,
  end: end,
  sessionType: sessionType,
  redirect: end == FlowEnd.redirect ? redirect : null,
  queued: queued,
  observesSheets: observesSheets,
);

void main() {
  group('flowEventProblems accepts', () {
    test('an ephemeral redirect: opening, opened, sheetSeen, '
        'redirectReceived, settled', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _redirect('1'),
          _settled('1'),
        ]),
        isEmpty,
      );
    });

    test('a standard session cancelled at the consent alert', () {
      expect(
        _check(
          [
            _opening('1'),
            _opened('1', type: OidcNativeSessionType.standard),
            _cancelled('1'),
            _settled('1'),
          ],
          end: FlowEnd.cancelled,
          sessionType: OidcNativeSessionType.standard,
        ),
        isEmpty,
      );
    });

    test('a queued flow superseded before it opened', () {
      expect(
        _check(
          [
            _opening('2'),
            _warning('2', 'waitingForDismissal'),
            _cancelled('2'),
          ],
          end: FlowEnd.superseded,
          queued: true,
        ),
        isEmpty,
      );
    });

    test('a live flow superseded after a deferred cancel', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _warning('1', 'cancelDeferred'),
          _sheetSeen('1'),
          _cancelled('1'),
          _settled('1'),
        ], end: FlowEnd.superseded),
        isEmpty,
      );
    });

    test('a timeout, reported as a failed event with the TIMEOUT code', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _timedOut('1'),
          _settled('1'),
        ], end: FlowEnd.timedOut),
        isEmpty,
      );
    });

    test('stale-sheet warnings after the flow settled', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _warning('1', 'cancelDeferred'),
          _warning('1', 'deferredCancelTimedOut'),
          _cancelled('1'),
          _settled('1'),
          _warning('1', 'staleSheetSeen', {
            'class': 'SFAuthenticationViewController',
          }),
          _warning('1', 'staleSheetGone'),
        ], end: FlowEnd.superseded),
        isEmpty,
      );
    });
  });

  group('flowEventProblems reports', () {
    test('no events at all', () {
      expect(_check([]), [contains('no events')]);
    });

    test('a flow that does not start with opening', () {
      expect(
        _check([_opened('1'), _sheetSeen('1'), _redirect('1'), _settled('1')]),
        contains(contains('opening')),
      );
    });

    test('a second terminal event', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _cancelled('1'),
          _cancelled('1'),
          _settled('1'),
        ], end: FlowEnd.superseded),
        contains(contains('[opening, opened, cancelled, cancelled]')),
      );
    });

    test('a redirect call whose events end in cancelled', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _cancelled('1'),
          _settled('1'),
        ]),
        contains(contains('[opening, opened, redirectReceived]')),
      );
    });

    test('a failed event that is not the timeout', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _failed('1'),
          _settled('1'),
        ], end: FlowEnd.timedOut),
        contains(contains('TIMEOUT')),
      );
    });

    test('the wrong session type', () {
      expect(
        _check([
          _opening('1'),
          _opened('1', type: OidcNativeSessionType.standard),
          _sheetSeen('1'),
          _redirect('1'),
          _settled('1'),
        ]),
        contains(contains('sessionType')),
      );
    });

    test('the wrong capture mode', () {
      expect(
        _check([
          _opening('1'),
          _opened('1', mode: OidcRedirectCaptureMode.authTab),
          _sheetSeen('1'),
          _redirect('1'),
          _settled('1'),
        ]),
        contains(contains('captureMode')),
      );
    });

    test('a redirect with the wrong scheme, code, state or error flag', () {
      final problems = _check([
        _opening('1'),
        _opened('1'),
        _sheetSeen('1'),
        _redirect(
          '1',
          scheme: 'other',
          hasCode: false,
          hasState: false,
          hasError: true,
        ),
        _settled('1'),
      ]);
      expect(problems, contains(contains('scheme')));
      expect(problems, contains(contains('hasCode')));
      expect(problems, contains(contains('hasState')));
      expect(problems, contains(contains('hasError')));
    });

    test('an ephemeral redirect with no sheetSeen', () {
      expect(
        _check([_opening('1'), _opened('1'), _redirect('1'), _settled('1')]),
        contains(contains('sheetSeen')),
      );
    });

    test('a sheetSeen naming another class', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1', 'UIAlertController'),
          _redirect('1'),
          _settled('1'),
        ]),
        contains(contains('UIAlertController')),
      );
    });

    test('two sheetSeen warnings', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _sheetSeen('1'),
          _redirect('1'),
          _settled('1'),
        ]),
        contains(contains('sheetSeen')),
      );
    });

    test('an opened flow with no settled warning', () {
      expect(
        _check([_opening('1'), _opened('1'), _sheetSeen('1'), _redirect('1')]),
        contains(contains('settled')),
      );
    });

    test('a settled warning before the terminal event', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _settled('1'),
          _redirect('1'),
        ]),
        contains(contains('settled')),
      );
    });

    test('a queued flow that settled', () {
      expect(
        _check(
          [
            _opening('2'),
            _warning('2', 'waitingForDismissal'),
            _cancelled('2'),
            _settled('2'),
          ],
          end: FlowEnd.superseded,
          queued: true,
        ),
        contains(contains('settled')),
      );
    });

    test('a flow cancelled before it opened that never waited', () {
      expect(
        _check([_opening('2'), _cancelled('2')], end: FlowEnd.superseded),
        contains(contains('waitingForDismissal')),
      );
    });

    test('a flow expected to wait for dismissal that did not', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _redirect('1'),
          _settled('1'),
        ], queued: true),
        contains(contains('waitingForDismissal')),
      );
    });

    test('a flow expected to start at once that waited', () {
      expect(
        _check([
          _opening('1'),
          _warning('1', 'waitingForDismissal'),
          _opened('1'),
          _sheetSeen('1'),
          _redirect('1'),
          _settled('1'),
        ], queued: false),
        contains(contains('waitingForDismissal')),
      );
    });

    test('events of another flow', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _redirect('2'),
          _settled('1'),
        ]),
        contains(contains('flow 2')),
      );
    });
  });

  group('flowEventProblems on macOS, which observes no sheets', () {
    test('accepts a redirect with neither sheetSeen nor settled', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _redirect('1'),
        ], observesSheets: false),
        isEmpty,
      );
    });

    test('accepts a cancel and a timeout with neither', () {
      expect(
        _check(
          [_opening('1'), _opened('1'), _cancelled('1')],
          end: FlowEnd.cancelled,
          observesSheets: false,
        ),
        isEmpty,
      );
      expect(
        _check(
          [_opening('1'), _opened('1'), _timedOut('1')],
          end: FlowEnd.timedOut,
          observesSheets: false,
        ),
        isEmpty,
      );
    });

    test('reports a sheetSeen warning', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _sheetSeen('1'),
          _redirect('1'),
        ], observesSheets: false),
        contains(contains('sheetSeen')),
      );
    });

    test('reports a settled warning', () {
      expect(
        _check([
          _opening('1'),
          _opened('1'),
          _redirect('1'),
          _settled('1'),
        ], observesSheets: false),
        contains(contains('settled')),
      );
    });
  });

  group('outcomeProblem', () {
    // The events of a call cancelled by mistake are consistent, so only the
    // outcome shows the fault.
    test('fails a step that had to return its redirect and did not', () {
      for (final outcome in [
        'cancelled',
        'error:SUPERSEDED',
        'error:TIMEOUT',
        'null',
        'HUNG',
      ]) {
        expect(
          outcomeProblem('round 0 auth', outcome),
          'round 0 auth ended $outcome, expected ok',
        );
      }
    });

    test('passes an outcome the step allows', () {
      expect(outcomeProblem('sign-in', 'ok'), isNull);
      const replaced = {'ok', 'error:SUPERSEDED'};
      expect(
        outcomeProblem('A', 'error:SUPERSEDED', allowed: replaced),
        isNull,
      );
      expect(
        outcomeProblem('A', 'cancelled', allowed: replaced),
        'A ended cancelled, expected ok or error:SUPERSEDED',
      );
    });
  });

  group('flowFinished', () {
    test('ends at the terminal event when no sheets are observed', () {
      expect(
        flowFinished([_opening('1'), _opened('1')], observesSheets: false),
        isFalse,
      );
      expect(
        flowFinished([
          _opening('1'),
          _opened('1'),
          _redirect('1'),
        ], observesSheets: false),
        isTrue,
      );
    });

    test('waits for settled once the flow opened', () {
      expect(
        flowFinished([_opening('1'), _opened('1'), _redirect('1')]),
        isFalse,
      );
      expect(
        flowFinished([
          _opening('1'),
          _opened('1'),
          _redirect('1'),
          _settled('1'),
        ]),
        isTrue,
      );
    });

    test('ends at the terminal event of a flow that never opened', () {
      expect(flowFinished([_opening('2')]), isFalse);
      expect(flowFinished([_opening('2'), _cancelled('2')]), isTrue);
    });
  });

  group('a flow that must not open', () {
    List<String> check(List<OidcNativeBrowserEvent> events) =>
        flowEventProblems(
          events,
          end: FlowEnd.superseded,
          sessionType: OidcNativeSessionType.ephemeral,
          queued: true,
          opens: false,
        );

    test('passes when it was superseded while still queued', () {
      expect(
        check([
          _opening('2'),
          _warning('2', 'waitingForDismissal'),
          _cancelled('2'),
        ]),
        isEmpty,
      );
    });

    test('fails when it presented before it was superseded', () {
      expect(
        check([
          _opening('2'),
          _warning('2', 'waitingForDismissal'),
          _opened('2'),
          _cancelled('2'),
          _settled('2'),
        ]),
        ['the flow opened, expected it never to present'],
      );
    });
  });

  group('presentationOrderProblems', () {
    test('accepts a flow that opens after the one ahead settled, past a '
        'flow that never opened', () {
      expect(
        presentationOrderProblems(
          [
            _opening('1'),
            _opened('1'),
            _opening('2'),
            _cancelled('2'),
            _opening('3'),
            _cancelled('1'),
            _settled('1'),
            _opened('3'),
          ],
          ['1', '2', '3'],
        ),
        isEmpty,
      );
    });

    test('rejects a sheet presented over the one ahead of it', () {
      expect(
        presentationOrderProblems(
          [
            _opening('1'),
            _opened('1'),
            _opening('2'),
            _opened('2'),
            _redirect('2'),
            _settled('2'),
            _redirect('1'),
            _settled('1'),
          ],
          ['1', '2'],
        ),
        ['flow 2 opened before flow 1 had settled'],
      );
    });

    test('without observed sheets, the flow ahead must have ended', () {
      List<String> problems(List<OidcNativeBrowserEvent> events) =>
          presentationOrderProblems(events, ['1', '2'], observesSheets: false);
      expect(
        problems([
          _opening('1'),
          _opened('1'),
          _opening('2'),
          _cancelled('1'),
          _opened('2'),
          _redirect('2'),
        ]),
        isEmpty,
      );
      expect(
        problems([
          _opening('1'),
          _opened('1'),
          _opening('2'),
          _opened('2'),
          _cancelled('1'),
          _redirect('2'),
        ]),
        ['flow 2 opened before flow 1 had ended'],
      );
    });
  });

  group('redirectUrlProblem', () {
    final expected = Uri.parse('com.example:/cb?code=c&state=s');

    test('accepts the expected URL', () {
      expect(redirectUrlProblem('sign-in', '$expected', expected), isNull);
    });

    test('rejects a missing URL', () {
      expect(redirectUrlProblem('sign-in', null, expected), isNotNull);
    });

    for (final (what, url) in [
      ('an appended fragment', 'com.example:/cb?code=c&state=s#extra'),
      ('an added authority', 'com.example://host/cb?code=c&state=s'),
      ('another parameter value', 'com.example:/cb?code=c&state=x'),
    ]) {
      test('rejects $what', () {
        expect(redirectUrlProblem('sign-in', url, expected), isNotNull);
      });
    }
  });
}
