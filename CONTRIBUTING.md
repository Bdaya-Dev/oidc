# Contributing

Thanks for helping with `oidc`. This repository is a Dart workspace with several packages under `packages/`, managed with [melos](https://melos.invertase.dev/).

By taking part you agree to follow the [code of conduct](CODE_OF_CONDUCT.md).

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

Each package's `CHANGELOG.md` is built by melos from the commit subjects on `main` since the package's last release. Releases run melos 7.x (the root `pubspec.yaml` asks for `^7.1.1`). A subject is listed in a package's changelog when its commit touches a file in that package's folder and its type is one of these:

| Type | Changelog | Version bump |
| --- | --- | --- |
| `feat` | listed | minor |
| `fix`, `perf`, `refactor`, `revert` | listed | patch |
| `docs` | listed | patch |
| any type with `!` or a `BREAKING CHANGE:` footer | listed first, marked **BREAKING** | major |
| `ci`, `test`, `chore`, `build`, `style` | not listed | none |

(melos 8.x still lists `docs` but no longer bumps the version for it.)

The merge queue squashes each pull request into one commit on `main`. The commit's subject is the PR title and its body is blank, so the title has to carry everything melos reads: the type, the scope, and `!` for a breaking change (`feat(oidc_core)!: require an issuer`). The subjects and bodies of your branch commits don't reach `main`.

Pick the title's type by who the change is for:

- A change that users of a package will notice (code under `lib/`, native code, `pubspec.yaml`, the README, the web `redirect.html` and `redirect_5x.html` pages that apps copy, or the example pub.dev shows) uses `feat`, `fix`, `perf`, `refactor` or `docs`, scoped to the package: `fix(oidc_core): reject a mismatched issuer`.
- A change that only touches CI, tests, the example app or tooling uses `ci`, `test` or `chore`, even when it fixes something: `ci(oidc): run the macOS jobs one at a time`, `test(oidc_core): cover an expired refresh token`, `chore(oidc_example): raise the iOS deployment target`. A `fix(ci): ...` title on a change to `packages/oidc/example/` would show up in `oidc`'s changelog as a bug fix.

The `changelog-commits` check in CI compares the title with everything the PR changes. It fails a title with a `feat`, `fix`, `perf`, `refactor`, `revert` or `docs` type that has a `ci`, `test`, `tests` or `e2e` scope on a change to a package. It also fails one of those types, except `docs`, when the PR changes only files that don't reach users: a package's `test/`, `integration_test/`, `patrol_test/`, `test_driver/`, `tool/`, `coverage/` or `benchmark/` folders, its `example/` folder apart from `web/redirect.html`, `web/redirect_5x.html` and the pub.dev example file, or its `analysis_options.yaml`, `dart_test.yaml`, `pubspec_overrides.yaml` or `.gitignore`.

If the PR changes files that reach users, the check also requires `!` in the title when a commit is breaking (`!` before the colon, or a `BREAKING CHANGE:` footer) and either has one of those listed types or itself changes such files. Mark a breaking title with `!`, because the check doesn't accept `BREAKING:` text in its place.

Editing the title runs the check again. Finish the title before you add the PR to the merge queue, because an edit made after that isn't checked.

To try a title before you open a PR:

```sh
python3 tool/ci/check_changelog_commits.py origin/main HEAD --title "fix(oidc_core): reject a mismatched issuer"
```

Put anything users need to know in the title, since the changelog has nothing else. For a breaking change, also add or update the migration guide for the coming major version in [`docs/migration/`](docs/migration/).

## Reporting security problems

Don't open a public issue. See [SECURITY.md](SECURITY.md).
