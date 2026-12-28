---
description: "Which OpenID Connect RP conformance profiles oidc is certified for, and what main passes in the conformance suite."
---

# Certification and conformance results

oidc 0.12.0 is OpenID Certified™ by Ahmed Fwela to the Basic RP profile of the OpenID Connect™ protocol ([listing](https://openid.net/developers/certified-openid-connect-implementations/)). Newer versions aren't certified. Instead, CI tests them against the [OpenID conformance suite](https://openid.net/certification/about-conformance-suite/): a change runs the plans on the platforms it can affect before it reaches `main`, and a nightly run repeats them on all platforms. The table compares the two.

## Profile comparison

| Profile | Certified (0.12.0) | Conformance suite in CI | Platforms |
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
| Front-Channel Logout | Not listed | 1 review | Web (supported); Linux and Windows ran the plan, see below |
| Back-Channel Logout | Not listed | Not run | None |
| 3rd Party-Init Login | Not listed | Not run | None |

"Not listed" means the OpenID Foundation page shows no such profile for oidc 0.12.0. It does not mean the profile fails.

Each count is the suite's verdict for one test module. A **warning** is a result the suite flags for attention, and **review** means a person has to read the log, which an unattended CI run can't do. Certification accepts both. It rejects failed and interrupted modules, and none appear. The one skipped module, in Basic, Form Post Basic and Config, tests an unsigned ID token.

The counts come from a passing CI run of a commit on `main` and are refreshed before each release. The [maintainer notes](maintainers/conformance-table.md) link that run and say how the counts are read. The [nightly runs](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=event%3Aschedule) show the latest state of `main`. Linux, Windows, macOS, iOS and web report the same counts wherever a plan runs. Android's log shows only whether each plan passed, and the four plans Android runs (Basic, Config, Implicit and Hybrid) all passed.

## Why some profiles are not run

The harness skips a plan when the platform or the CI runner can't take part in it. A skipped plan counts as not run, not as passed.

- **Dynamic RP:** the suite fetches a signed request object from an HTTPS URL the app has to serve, and a CI runner behind NAT can't serve one. `oidc` does support [dynamic client registration](oidc-dynamic-client-registration.md), and the `oidc_core` unit tests cover it.
- **Back-Channel Logout:** the provider POSTs a logout token straight to the app, and the runner isn't reachable from the suite.
- **3rd Party-Init Login:** the suite sends the user's browser to the app's `initiate_login_uri`. The example app has no route or deep link for that entry point, so this is a coverage gap in the harness and not something CI can't reach.
- **Session Management:** `oidc` monitors the session with `check_session_iframe` on the web only. See [Session management](oidc-session-management.md).
- **Form Post:** the response arrives as an HTTP POST. That works with the loopback listener on Linux and Windows. A custom-scheme redirect on Android, iOS and macOS can't receive a POST, and a web page script can't read one.
- **RP-Initiated and Front-Channel Logout:** the suite builds the origin for `session_state` from the redirect URI. A private-use scheme such as the one Android, iOS and macOS use has no host, so the suite fails before it issues a redirect. The harness skips these plans on those platforms.

## Front-channel logout on desktop

Front-channel logout works on the web only. `oidc_desktop` doesn't listen for front-channel requests: `listenToFrontChannelLogoutRequests` returns an empty stream. The harness still runs the plan on Linux and Windows, and the suite reports review there. The suite sets that result when the iframe's `onload` callback fires, and the callback also fires when the page fails to load. A person reading the Linux or Windows log would not pass it, so the table counts web as the only supported platform.
