# Working on oidc

This repository holds `oidc`, a federated OpenID Connect and OAuth 2.0 client for Flutter and Dart, and the packages it is built from. [CONTRIBUTING.md](CONTRIBUTING.md) has the setup and test commands; this file sets the standard every change has to meet.

## The quality bar

The packages are held to the Flutter Favorite criteria (docs.flutter.dev/packages-and-plugins/favorites): package score, permissive licences, a GitHub tag for every published version, feature completeness, a verified publisher, general usability, good CPU and memory behaviour, and high quality dependencies. A change must not lower any of them:

- It keeps pub points where they are or raises them. Check with `pana` before a release.
- Public API has dartdoc comments that match the code. Read a member's implementation before documenting it.
- Every published package needs a runnable example in `example/`. Some don't have one yet; add it when you work on that package.
- Packages that support the web stay Wasm-ready.
- Remove `@Deprecated` members in the next major release, because the `remove_deprecations_in_breaking_versions` lint (enabled by very_good_analysis) flags them, and pana counts lint findings against pub points. If the next release is already a major, make the change directly instead of deprecating first.
- Breaking changes get a migration guide on the docs site.

## Before you change a design

- Research first, and cite the source in the PR: the RFC or OpenID spec, the platform's own documentation, and prior art such as AppAuth.
- Find out why the current code is the way it is (`git log -S`, `git blame`, the original PR) before you replace it.
- The design supports several `OidcUserManager` instances in one app. Keep every change safe for that.
- Ask the owner through AskUserQuestion when a decision is theirs to make, with two to four concrete options.

## Every behaviour change

- Write the failing test first, then the fix.
- Update the example app (`packages/oidc/example`) when the change is visible to users.
- Cover it in the E2E suite that runs against the OpenID Foundation conformance suite (`packages/oidc/example/integration_test/` and `packages/oidc/example/patrol_test/`) when it touches a sign-in, sign-out or token flow.
- Never skip or delete a failing test. Fix the cause.

## CI and tests

- A CI gate decides pass or fail from structured output: `--file-reporter json:` for Dart and Flutter tests, JUnit XML, `xcrun xcresulttool` JSON, Playwright JSON, Patrol's machine reports, or the app's JSONL event file. Don't grep human log text when a structured source exists or can be added. Grep is acceptable only on spec-defined line formats such as lcov `SF:` lines.
- No `|| true`. Handle the expected exit code explicitly.
- A gate fails closed: a missing report, a parse error or zero matched tests is a failure.
- Flaky tests get a root cause and a fix. Don't re-run a job until it passes and call that a fix.
- A skipped, cancelled or never-run job is not a pass. Treat a red job as infrastructure only when its log shows a known infrastructure failure (for example, a runner that was never acquired, an emulator that dropped offline, or a rate-limited Maven download), and say which one in the PR.
- Self-hosted runners never run pull requests from forks or Dependabot.

## Git and pull requests

- Follow the commit rules in CONTRIBUTING. In addition, mark breaking changes with `!` (`feat(oidc_core)!: ...`) in both the commit subject and the PR title. Squash merges keep no commit body, so the `!` in the PR title is what melos sees for the major bump. Keep `BREAKING CHANGE:` and `BREAKING:` out of PR descriptions unless the change is breaking, because merge commits carry them into melos. It leaves `deps:` commits out of changelogs.
- A squash merge always uses the PR title as the commit subject, so the PR title must read as a correct changelog line.
- Merge only after the reviewer's pass on the exact head commit, with every CI job green on that commit. A red job counts as infrastructure only under the rule in the CI section.
- Branches with an open PR are shared. Add commits on top and merge `main` in. Never rebase, amend or force-push them, including `--force-with-lease`.
- No closing keywords (`fixes #123`) in commits or PR bodies. Close issues by hand.
- Never use `--no-verify` or silence a failing hook.

## Review

Every PR gets its own reviewer working from a fresh context, and the verdict is posted on the PR as a GitHub review. The reviewer:

1. Reviews the exact head commit. Any commit pushed after a pass (a fix, a merge from `main`, a CI change) needs a new review before merge.
2. Checks end to end that the change does what the PR claims, with a test, a mutation or a CI log as proof.
3. Sweeps every changed hunk for: futures that are never awaited or whose errors are lost; cleanup that replaces the original error; timers and callbacks that can fire late, twice or for an earlier flow; retries of requests that are not idempotent; security checks that fail open; shell pitfalls (`set -e` with command substitution, unquoted or newline-unsafe paths from git, unguarded `cd` and `mktemp`); cache keys that miss an input; paths from users that aren't normalised; destructive actions (forgetting the user, deleting tokens) that run on an error that doesn't justify them; and regression tests that don't assert the bad value itself.
4. Reports real bugs it finds in code the PR touches, even when they predate the PR.
5. Stays read-only: it never runs anything that could push, publish, post or call a write API. On Windows Git Bash, a `C:/...` entry in `PATH` breaks command stubs and runs the real binary, so a "dry run" is not safe there.

Bot reviews such as CodeRabbit are optional input and never a merge gate.

## Docs

- Write plain, specific prose: say what the reader needs, with no filler, hype or em dashes.
- User-facing docs (READMEs, the docs site, pub.dev pages) carry no commit hashes, CI run IDs, measurement dates or internal PR and issue numbers. Maintainer details go in `docs/maintainers/`.
- Every command in a doc does what the next sentence says it does.
- `mkdocs build --strict` passes.

## Dependencies

- When a stale or abandoned upstream package blocks us, fork it as a `*_plus` package with its licence and credit intact, and roll forward. `jose_plus`, `crypto_keys_plus`, `x509_plus` and `pointycastle_plus` are maintained this way.
- The E2E suite runs on `patrol_plus` and `patrol_cli_plus` from the Bdaya-Dev/patrol fork. Fix Patrol bugs in the fork rather than working around them here.

## Agents

- Choose each subagent's model for its task: haiku for mechanical work, sonnet for standard implementation, opus for architecture, security, native iOS and Android work, and review.
- Give each worker its own git worktree.

## Owner approval

Ask the owner before anything public or hard to undo: posting issue or PR comments (the reviewer's verdict on a PR is the exception), closing issues, publishing to pub.dev, cutting a release, or changing repository settings and branch protection. Show the exact text or command when you ask.
