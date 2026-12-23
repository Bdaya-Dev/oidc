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

## Reporting security problems

Don't open a public issue. See [SECURITY.md](SECURITY.md).
