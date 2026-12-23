# Contributing

Thanks for helping with `oidc`. This repository is a Dart workspace with several packages under `packages/`, managed with [melos](https://melos.invertase.dev/).

## Set up

You need the stable [Flutter SDK](https://docs.flutter.dev/get-started/install), version 3.41 or newer (the root `pubspec.yaml` sets the exact constraint).

```sh
flutter pub get
```

Run it once at the repository root. The root `pubspec.yaml` declares a pub workspace, so this resolves every package together. Melos is a dev dependency of the workspace, so run it as `dart run melos <command>`.

## Run the tests

CI runs these scripts, defined in the root `pubspec.yaml`:

```sh
dart run melos run format       # check formatting
dart run melos run analyze      # dart analyze in every package
dart run melos run test:vm      # pure Dart packages on the VM
dart run melos run test:flutter # Flutter packages
dart run melos run test:web:chrome
dart run melos run test:oidc_web:chrome
```

To work on one package, run its tests from its folder:

```sh
cd packages/oidc_core
dart test
```

Code that depends on the browser needs a browser platform. In `oidc_web_core`, for example:

```sh
cd packages/oidc_web_core
dart test --platform chrome
```

In `oidc_web`, use `flutter test --platform chrome`. Plain `flutter test` skips its browser-only tests.

Some packages have generated code. After you change a model or the Pigeon definition in `oidc_platform_interface`, run `dart run melos run generate`.

The crypto and web packages (`pointycastle_plus`, `crypto_keys_plus`, `x509_plus`, `jose_plus`, `oidc_core`, `oidc_web_core`) also run under `dart2wasm` in Chrome in CI. To check one locally, run `dart test --platform chrome --compiler dart2wasm` in its folder.

Platform integration tests (`integration_test/`) need a device or emulator. CI runs them for Android, iOS, macOS, Linux and Windows.

## Commits and pull requests

- Use [conventional commits](https://www.conventionalcommits.org/) with the package as the scope, for example `fix(oidc_core): reject a mismatched issuer` or `docs(oidc_android): clarify manifest setup`. Melos reads these to pick version bumps.
- Don't edit `CHANGELOG.md` files or package versions. The release workflows generate them.
- Add or update tests with your change, and fill in the pull request template.
- Open an issue first if you plan a large change.

## Commits and changelogs

Each package's `CHANGELOG.md` is built from the individual commits of the pull requests merged since its last release. This repository merges pull requests with merge commits, so every commit on your branch ends up in the history, and the PR title is not used. melos lists a commit in a package's changelog when the commit touches a file in that package's folder and its type is one of these:

| Type | Changelog | Version bump |
| --- | --- | --- |
| `feat` | listed | minor |
| `fix`, `perf`, `refactor`, `revert` | listed | patch |
| `docs` | listed | patch |
| any type with `!` or a `BREAKING CHANGE:` footer | listed first, marked **BREAKING** | major |
| `ci`, `test`, `chore`, `build`, `style` | not listed | none |

So pick the type by who the change is for:

- A change that users of a package will notice (code under `lib/`, native code, `pubspec.yaml`, the README) uses `feat`, `fix`, `perf`, `refactor` or `docs`, scoped to the package: `fix(oidc_core): reject a mismatched issuer`.
- A change that only touches CI, tests, the example app or tooling uses `ci`, `test` or `chore`, even when it fixes something: `ci(oidc): run the macOS jobs one at a time`, `test(oidc_core): cover an expired refresh token`, `chore(oidc_example): raise the iOS deployment target`. A `fix(ci): ...` commit that edits `packages/oidc/example/` would show up in `oidc`'s changelog as a bug fix.
- If one commit mixes both, split it.

The `changelog-commits` check in CI enforces this. It fails a PR when a commit has a `feat`, `fix`, `perf`, `refactor`, `revert` or `docs` type and either has a `ci`, `test`, `tests` or `e2e` scope, or (for every type except `docs`) changes only files in a package's `test/`, `integration_test/`, `patrol_test/`, `test_driver/`, `example/`, `tool/`, `coverage/` or `benchmark/` folders or its `analysis_options.yaml`, `dart_test.yaml`, `pubspec_overrides.yaml` or `.gitignore`. To fix a failure, reword the commit (`git rebase -i origin/main`, mark it `reword`, then push with `--force-with-lease`). You can run the same check locally before you push:

```sh
python3 tool/ci/check_changelog_commits.py origin/main HEAD
```

Commit bodies don't go into changelogs, so put anything users need in the subject line. For a breaking change, also add or update the migration guide for the coming major version in [`docs/migration/`](docs/migration/).

## Reporting security problems

Don't open a public issue. See [SECURITY.md](SECURITY.md).
