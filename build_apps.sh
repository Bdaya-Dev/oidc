#!/usr/bin/env bash
# Builds the release bundles: the plugin app with two plugin versions, and the
# store app with the released store and with the one of the pull request.
set -euo pipefail
out="$1"
root="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
mkdir -p "$out"

build() { # name, project name, source folder, pubspec
  local dir="$work/$1"
  flutter create --platforms=linux --org com.example --project-name "$2" "$dir" >/dev/null
  rm -rf "$dir/test" "$dir/pubspec.lock"
  cp "$root/$3/main.dart" "$dir/lib/main.dart"
  cp "$root/$3/$4" "$dir/pubspec.yaml"
  (
    cd "$dir"
    flutter pub get
    grep -A 8 -E '^  (flutter_secure_storage_linux|oidc_default_store):' pubspec.lock || true
    flutter build linux --release
  )
  cp -r "$dir/build/linux/x64/release/bundle" "$out/$1"
}

build plugin-3.0.3 plugin_probe plugin_app pubspec-3.0.3.yaml
build plugin-4.0.0-beta.1 plugin_probe plugin_app pubspec-4.0.0-beta.1.yaml
build store-old store_probe store_app pubspec-old.yaml
build store-new store_probe store_app pubspec-new.yaml
