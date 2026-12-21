---
description: "Which OpenID Connect RP conformance profiles oidc is certified for, and what the latest version passes in the conformance suite."
---

# Certification and conformance results

This page covers two separate things. Only the first is certification.

- **Certified:** version 0.12.0 is listed by the OpenID Foundation on its [certified implementations page](https://openid.net/developers/certified-openid-connect-implementations/) under Dart/Flutter, for the **Basic RP** profile. The listing gives no certification date and does not link a certification package.
- **Latest code, not certified:** the `main` branch runs the OpenID conformance suite in CI. These results are our own test runs, and nobody has certified them. They were measured on `main` at `ef245dfa` (21 December 2026), which is ahead of the last release, 5.0.2: it includes the iOS flow-sequencing fix (#504) and the Android fix (#508), which are not in any published `oidc_*` release.

## Profile comparison

| Profile | Certified (0.12.0) | main at ef245dfa (unreleased), conformance suite in CI. Not certified | Platforms that ran it |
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

The counts are the suite's verdict for each test module in a plan. A **warning** means the module finished with a result the suite flags for attention. A **review** means the suite wants a person to look at the log, and an unattended CI run can't. Certification accepts passed, review, warning and skipped results, and rejects failed and interrupted ones. Every module in the table finished with one of those four results, and no failed or interrupted module appears in these runs. The skipped module in Basic and Config is `oidcc-client-test-idtoken-sig-none`, which tests an unsigned ID token.

The results come from the [Test and Code Coverage workflow](https://github.com/Bdaya-Dev/oidc/blob/main/.github/workflows/tests.yaml), [run 50712881909](https://github.com/Bdaya-Dev/oidc/actions/runs/50712881909) on `main` at commit `ef245dfa` (21 December 2026). Every job in that run passed on the first attempt. The numbers are identical on the platforms where a plan ran, except where noted below.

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

## Where the evidence is thin

- The Android job log contains the Patrol pass or fail line for each plan but not the suite's per-module verdicts. Android's Basic, Config, Implicit and Hybrid counts are therefore taken from the other platforms. The Android plans themselves passed.
- On Android and iOS, the skipped plans show up as passing tests that took one to four seconds, and the harness code explains why. The skip message itself is in the macOS, Linux, Windows and web logs.
- The OpenID Foundation listing has no certification date and no link to a certification package, so this page can't give either.

## How to refresh this table

The numbers come from one run of the [Test and Code Coverage workflow](https://github.com/Bdaya-Dev/oidc/blob/main/.github/workflows/tests.yaml) on `main`. Re-run them at each release tag, so the column describes a published version, then update the column header, the date and the counts.

1. Pick a fully green run: `gh run list --branch main --workflow "Test and Code Coverage"`. For a release, run the workflow at the tag.
2. List the jobs: `gh run view <run-id> --json jobs`. This run used 156487185714 (Linux rest), 156487185557 (web), 156487185725 (macOS), 156487185796 (iOS light) and 156487185610 (iOS heavy).
3. Read the verdicts: `gh api repos/Bdaya-Dev/oidc/actions/jobs/<job-id>/logs | grep -a "Suite verdict for"`. Group them by the preceding `Running OIDC conformance plan:` line.
4. Android job logs hold only Patrol pass and fail lines, and the iOS logs have no plan headers, so take the iOS counts from the sum of the light and heavy shards.
