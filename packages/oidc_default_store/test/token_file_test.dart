// The rules that every place for the tokens shares.
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_default_store/src/token_file.dart';

const _a = 'oidc.a.secureTokens.';
const _b = 'oidc.b.secureTokens.';
const _startedOver = {TokenFile.startedOver: ''};

/// A session as the store keeps it.
Map<String, String> _session(String session, String user) => {
  '${session}currentToken': user,
  '${session}userInfo': user,
  importMark(session): '',
};

void main() {
  test('a name with a further secureTokens belongs to another manager', () {
    const none = 'oidc.secureTokens.';
    for (final (session, name, isOfSession) in [
      (none, '${none}currentToken', true),
      (none, '${none}client_registration.https://op.example.com', true),
      // The manager with the id secureTokens, and one whose id starts with it.
      (none, '${none}secureTokens.currentToken', false),
      (none, '${none}x.secureTokens.currentToken', false),
      ('${none}secureTokens.', '${none}secureTokens.currentToken', true),
      (none, '${_a}currentToken', false),
      (_a, '${_a}currentToken', true),
    ]) {
      expect(isNameOf(session, name), isOfSession, reason: '$session $name');
    }
  });

  group('what was set aside', () {
    test('changes nothing if there is none, and an old mark goes', () {
      final current = _session(_a, 'a');
      expect(withSetAside(current, []), current);
      expect(withSetAside({...current, ..._startedOver}, []), current);
    });

    test('brings back every session that was not saved or ended since', () {
      final older = {..._session(_a, 'old'), '${_a}extra': 'old'};
      final others = _session(_b, 'b');
      for (final current in [
        {'${_a}currentToken': 'new', importMark(_a): 'ended'},
        {importMark(_a): ''},
      ]) {
        expect(
          withSetAside(current, [
            {...older, ...others, ..._startedOver},
          ]),
          {...current, ...others},
        );
      }
    });

    test('brings a session back whole, and keeps what only an unfinished '
        'sign-in has', () {
      expect(
        withSetAside(
          {'${_a}nonce': 'new', '${_a}registration': 'new'},
          [
            {..._session(_a, 'old'), '${_a}registration': 'old'},
          ],
        ),
        {
          ..._session(_a, 'old'),
          '${_a}registration': 'old',
          '${_a}nonce': 'new',
        },
      );
    });

    test('counts by its age, and not at all behind one that cannot be '
        'read', () {
      final current = _session('oidc.c.secureTokens.', 'c');
      final newer = {..._session(_a, 'newer'), 'clean: $_a': ''};
      final older = {..._session(_a, 'older'), ..._session(_b, 'older')};
      expect(withSetAside(current, [newer, older]), {
        ...current,
        ...newer,
        ..._session(_b, 'older'),
      });
      expect(withSetAside(current, [newer, null, older]), {
        ...current,
        ...newer,
        ..._startedOver,
      });
      expect(withSetAside(current, [null, newer]), {
        ...current,
        ..._startedOver,
      });
    });
  });
}
