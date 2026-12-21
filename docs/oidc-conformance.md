---
description: "Which OpenID Connect RP conformance profiles oidc is certified for, and what the latest version passes in the conformance suite."
---

# Certification and conformance results

This page covers two separate things. Only the first is certification.

- **Certified:** version 0.12.0 is listed by the OpenID Foundation on its [certified implementations page](https://openid.net/developers/certified-openid-connect-implementations/) under Dart/Flutter, for the **Basic RP** profile. The listing gives no certification date and does not link a certification package.
- **Latest version, not certified:** the current release (5.0.2) runs against the same conformance suite in CI. Those results are our own test runs. Nobody has certified them.

## Profile comparison

| Profile | Certified (0.12.0) | Latest (5.0.2), conformance suite in CI. Not certified | Platforms that ran it |
| --- | --- | --- | --- |
| Basic RP | Yes | 12 passed, 1 warning, 1 skipped | Android, iOS, macOS, Linux, Windows, web |
| Config RP | Not listed | 5 passed, 1 skipped | Android, iOS, macOS, Linux, Windows, web |
| Implicit RP | Not listed | 27 passed | Android, iOS, macOS, Linux, Windows, web |
| Hybrid RP | Not listed | 45 passed, 3 warnings | Android, iOS, macOS, Linux, Windows, web |
| Dynamic RP | Not listed | Not run | None |
| Form Post Basic RP | Not listed | 12 passed, 1 warning, 1 skipped | Linux, Windows |
| Form Post Implicit RP | Not listed | 27 passed | Linux, Windows |
| Form Post Hybrid RP | Not listed | 45 passed, 3 warnings | Linux, Windows |
| RP-Initiated Logout | Not listed | 3 review | Linux, Windows, web |
| Session Management | Not listed | 1 passed | Web |
| Front-Channel Logout | Not listed | 1 review | Linux, Windows, web |
| Back-Channel Logout | Not listed | Not run | None |
| 3rd Party-Init Login | Not listed | Not run | None |

"Not listed" means the OpenID Foundation page shows no such profile for oidc 0.12.0. It does not mean the profile fails.

The counts are the suite's verdict for each test module in a plan. A **warning** means the module finished with a result the suite flags for attention. A **review** means the suite wants a person to look at the log, and an unattended CI run can't. Certification accepts passed, review, warning and skipped results, and rejects failed and interrupted ones. Every module in the table finished with one of those four results, and no failed or interrupted module appears in these runs. The skipped module in Basic and Config is `oidcc-client-test-idtoken-sig-none`, which tests an unsigned ID token.

The results come from the [Test and Code Coverage workflow](https://github.com/Bdaya-Dev/oidc/blob/main/.github/workflows/tests.yaml), [run 50712881909](https://github.com/Bdaya-Dev/oidc/actions/runs/50712881909) on `main` at commit `ef245dfa` (21 December 2026). Every job in that run passed on the first attempt. The numbers are identical on the platforms where a plan ran, except where noted below.

## Why some profiles are not run

The harness skips a plan when the platform or the CI runner can't take part in it. A skipped plan counts as not run, not as passed.

- **Dynamic RP:** the suite fetches a signed request object from an HTTPS URL the app has to serve, and a CI runner behind NAT can't serve one. `oidc` does support [dynamic client registration](oidc-dynamic-client-registration.md), and the `oidc_core` unit tests cover it.
- **Back-Channel Logout:** the provider POSTs a logout token straight to the app, and the runner isn't reachable from the suite.
- **3rd Party-Init Login:** the provider calls an `initiate_login_uri` that the example app doesn't host.
- **Session Management:** `oidc` monitors the session with `check_session_iframe` on the web only. See [Session management](oidc-session-management.md).
- **Form Post:** the response arrives as an HTTP POST. That works with the loopback listener on Linux and Windows. A custom-scheme redirect on Android, iOS and macOS can't receive a POST, and a web page script can't read one.
- **RP-Initiated and Front-Channel Logout:** the suite builds the origin for `session_state` from the redirect URI. A private-use scheme such as the one Android, iOS and macOS use has no host, so the suite fails before it issues a redirect. The harness skips these plans on those platforms.

## Where the evidence is thin

- The Android job log contains the Patrol pass or fail line for each plan but not the suite's per-module verdicts. Android's Basic, Config, Implicit and Hybrid counts are therefore taken from the other platforms. The Android plans themselves passed.
- On Android and iOS, the skipped plans show up as passing tests that took one to four seconds, and the harness code explains why. The skip message itself is in the macOS, Linux, Windows and web logs.
- The OpenID Foundation listing has no certification date and no link to a certification package, so this page can't give either.
