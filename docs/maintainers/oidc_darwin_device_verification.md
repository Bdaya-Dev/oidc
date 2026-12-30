# oidc_darwin on-device verification checklist

Check this list on real hardware when the native code of `oidc_darwin` changes.
Run the `packages/oidc/example` app on each platform.

## What CI already runs

CI signs in through real `ASWebAuthenticationSession`s, against the conformance
suite and against a small server inside the test.

- iOS simulator, light shard (`patrol_test/chain_503_test.dart`): the round trips
  and their native events, `additionalHeaderFields`, the chained and
  multi-manager flows and an end-session over an app modal. A cookie from a
  standard sign-in reaches the next standard one but no ephemeral one, and two
  ephemeral ones share none. Patrol taps Continue and Cancel on the consent
  alert and Cancel on the sheet.
  The nightly runs the same file on iOS 27.
- Hosted macOS runner (`integration_test/native_stub_test.dart`): the same without
  taps and without the app modal, in Safari. For cookies that leaves the two
  ephemeral sign-ins.
- CocoaPods: both platforms are built without Swift Package Manager, and the macOS
  app starts once and must register `oidc_darwin`.

Only hardware shows the `.https` callback, several scenes on an iPad, the cookies
of a browser someone uses every day, and timing without a simulator's load.

## iPhone (real device)

- [ ] Registration: at runtime, `OidcPlatform.instance is OidcDarwin` is true.
      An old registrant bug (the same `dartPluginClass` for both platforms,
      flutter/flutter#113720 and #137607) is fixed on current Flutter, but confirm.
- [ ] Full authorize round-trip (login) succeeds and returns to the app.
- [ ] End-session (logout) round-trip succeeds.
- [ ] Cancel mid-flow: dismiss the sheet. There is no crash (the retained
      `contextProvider`, #213), and the Dart future resolves to "cancelled".
- [ ] Ephemeral session (`prefersEphemeralWebBrowserSession: true`) shows no
      shared cookies.
- [ ] iOS 17.4+ device: the `.https` (Universal-Link) callback branch and
      `additionalHeaderFields` path (requires an Associated Domains entitlement).
- [ ] The Azure end-session `presentationContextInvalid` ("-3") case resolves to
      null (treated as a closed session), not an error.
- [ ] `nativeBrowserEvents()` streams opening/opened/redirectReceived/cancelled/failed.

## Mac (real device)

- [ ] `OidcPlatform.instance is OidcDarwin` is true.
- [ ] Authorize + end-session + cancel + ephemeral, as above.
- [ ] macOS 14.4+: the `.https` callback + `additionalHeaderFields` path.
- [ ] AppKit presentation anchor resolves (key window, then main window, then first
      window), including from an `LSUIElement` or pre-window state if applicable.
- [ ] `nativeBrowserEvents()` streams on macOS.

## Chained and multi-manager flows (#503, iOS)

Not verified on a real device until these are done.

- [ ] End-session, then login immediately (no delay): the login sheet appears,
      no "Attempted to present ... being dismissed" in the device log, both
      Futures complete.
- [ ] Two `OidcUserManager` instances start a login at the same instant: the
      first resolves `null` (superseded), the second shows its sheet and completes.
- [ ] Two managers chained: A completes, B starts right away: B waits for A's
      sheet to go (`waitingForDismissal`), then presents.
- [ ] Logout while an app modal is open (multi-scene iPad if available): the
      Future still completes (at most about 2 s late, `settleCapReached`).
- [ ] Slow sheet: with `preferEphemeral` true and then false, start a login and wait
      well over 2 s before interacting (consent alert, slow network). The flow is
      never cancelled, restarted or failed by the plugin; it completes when you
      finish, and `flowTimeoutSeconds` is the only bound.
- [ ] Standard session: tap Cancel/supersede the flow right after tapping Continue on
      the consent alert (about 50 ms window). No orphan sheet stays on screen.
      CI doesn't cover this: on the simulator the app became active again only
      after the sheet had shown, so a test can't tell when the alert has gone.
- [ ] Cancel before the sheet: with `preferEphemeral` true, start a login, call
      `cancelInteraction()` at once, then start a second login. The first sheet
      appears and closes by itself (`cancelDeferred`, then `sheetSeen` and
      `cancelled`), the second sheet shows and completes, and nothing stays on
      screen. Note how long the second sheet takes to appear.
- [ ] `sheetSeen` warning reports `SFAuthenticationViewController` each round
      (proves the presentation probe sees the sheet).
- [ ] macOS behaves as before (no added latency, no new warnings).

## Both build systems

- [ ] One pass with Swift Package Manager enabled.
- [ ] One pass with CocoaPods (SwiftPM disabled). This confirms the single
      `darwin/oidc_darwin.podspec` (`s.ios.`/`s.osx.` split) produces parity.
- [ ] The example's `GeneratedPluginRegistrant.{m,swift}` regenerate to import
      `oidc_darwin` and call `OidcPlugin.register(...)` (don't hand-edit them; run a
      clean build or `pod install`).

## Notes

- Deployment floors are preserved: iOS 13.0 / macOS 10.15.
- The Pigeon channel name is keyed on `oidc_platform_interface`, not on the impl
  package, so the wire protocol is unchanged by the merge.
