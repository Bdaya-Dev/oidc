// A timer that a hook started calls the manager after the check or the sign-in
// that ran the hook has ended. The call counts like any other call of the app.

import 'dart:async';
import 'dart:convert';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// The work whose hook starts the timer.
enum _Work { check, signIn }

/// Lets [work] end and signs its user out, and somebody else in if [signedIn].
/// After that, a timer from the hook of [work] runs [call].
Future<void> _late(
  _Work work,
  OidcInitMode mode, {
  required bool signedIn,
  required Future<void> Function(Harness h) call,
  required Future<void> Function(Harness h) check,
}) => inFakeTime(() async {
  late Harness h;
  Future<void>? called;
  h = Harness(
    Scenario(
      accessTokenExpired: work == _Work.check,
      hooks: OidcUserManagerHooks(
        token: OidcHook(
          modifyRequest: (request) async {
            called ??= Future.delayed(
              const Duration(minutes: 3),
              () => call(h),
            );
            return request;
          },
        ),
      ),
    ),
  );
  await h.start(mode);
  expect(called, work == _Work.check ? isNotNull : isNull);
  if (work == _Work.signIn) {
    await h.manager.forgetUser();
    await h.signInAsOther();
  }
  await h.manager.forgetUser();
  if (signedIn) {
    await h.signInAsOther();
  }
  expect(h.signedIn, signedIn);

  await called;
  await h.settle();
  await check(h);
  await h.manager.dispose();
});

void main() {
  for (final mode in OidcInitMode.values) {
    for (final work in _Work.values) {
      group('${mode.name}, a timer from a hook of ${work.name}:', () {
        for (final MapEntry(key: name, value: signOut)
            in <String, Future<void> Function(Harness h)>{
              'forgetUser()': (h) => h.manager.forgetUser(),
              'logout()': (h) => h.manager.logout(),
            }.entries) {
          test('$name signs out who signed in since', () async {
            await _late(
              work,
              mode,
              signedIn: true,
              call: signOut,
              check: (h) async {
                expect(h.signedIn, isFalse);
                expect(await h.storedRefreshToken(), isNull);
              },
            );
          });
        }

        test('a sign-in after a sign-out goes through', () async {
          await _late(
            work,
            mode,
            signedIn: false,
            call: (h) async => expect(await h.signInAsOther(), isNotNull),
            check: (h) async {
              expect(h.manager.currentUser?.uid, 'user-2');
              expect(await h.storedRefreshToken(), 'rt-pw');
            },
          );
        });

        // A subclass can call this from the callback of a platform plugin.
        test('saveUser() saves', () async {
          await _late(
            work,
            mode,
            signedIn: true,
            call: (h) =>
                h.manager
                // ignore: invalid_use_of_protected_member
                .saveUser(h.manager.currentUser!.setAttributes({'a': 1})),
            check: (h) async {
              final stored = await h.store.get(
                OidcStoreNamespace.secureTokens,
                key: OidcConstants_Store.currentUserAttributes,
              );
              expect(jsonDecode(stored!), {'a': 1});
            },
          );
        });
      });
    }
  }
}
