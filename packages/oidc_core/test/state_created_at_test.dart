// A stored state says exactly when its operation began, in a way that every
// version of the package can read.

import 'dart:convert';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

final _began = DateTime.utc(2026, 12, 28, 10, 30, 15, 250);

OidcAuthorizeState _signIn(DateTime createdAt) => OidcAuthorizeState(
  redirectUri: Uri.parse('app://callback'),
  codeChallenge: null,
  originalUri: null,
  nonce: 'n',
  clientId: 'c',
  extraTokenParams: null,
  extraTokenHeaders: null,
  options: null,
  createdAt: createdAt,
);

OidcEndSessionState _signOut(DateTime createdAt) => OidcEndSessionState(
  postLogoutRedirectUri: Uri.parse('app://out'),
  originalUri: null,
  options: null,
  createdAt: createdAt,
);

Map<String, dynamic> _stored(OidcState state) =>
    jsonDecode(state.toStorageString()) as Map<String, dynamic>;

void main() {
  for (final MapEntry(key: name, value: create)
      in <String, OidcState Function(DateTime)>{
        'sign-in': _signIn,
        'sign-out': _signOut,
      }.entries) {
    group('the state of a $name', () {
      test('keeps the exact time', () {
        final written = create(_began).toStorageString();
        final read = OidcState.fromStorageString(written);
        expect(read.createdAt, _began);
        expect(read.toStorageString(), written);
      });

      test('keeps a local time as the same moment', () {
        final read = OidcState.fromStorageString(
          create(_began.toLocal()).toStorageString(),
        );
        expect(read.createdAt.isAtSameMomentAs(_began), isTrue);
      });

      test('has whole seconds in created_at, rounded up', () {
        final stored = _stored(create(_began));
        expect(stored['created_at'], isA<int>());
        expect(
          stored['created_at'],
          DateTime.utc(2026, 12, 28, 10, 30, 16).millisecondsSinceEpoch ~/ 1000,
        );
      });

      test('is read when it has whole seconds only', () {
        final stored = _stored(create(_began))..remove('created_at_us');
        expect(
          OidcState.fromStorageString(jsonEncode(stored)).createdAt,
          DateTime.utc(2026, 12, 28, 10, 30, 16),
        );
      });
    });
  }
}
