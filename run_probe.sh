#!/usr/bin/env bash
# Builds the native clients and runs every case. Results: out/results.jsonl
set -euo pipefail
system="$1"
root="$(cd "$(dirname "$0")" && pwd)"
cd "$root"
mkdir -p out bin bundles
tar -C bundles -xzf bundles.tgz

for version in 3.0.3 4.0.0-beta.1; do
  mkdir -p "plugin/$version"
  curl -fsSL "https://pub.dev/api/archives/flutter_secure_storage_linux-$version.tar.gz" | tar -C "plugin/$version" -xz
done
# 3.0.3 with one change: what it stores is Base64 of the JSON.
cp -r plugin/3.0.3 plugin/3.0.3-base64
python3 base64_variant.py plugin/3.0.3-base64/linux/include/Secret.hpp

for version in 3.0.3 4.0.0-beta.1 3.0.3-base64; do
  # shellcheck disable=SC2046
  g++ -std=c++17 -O2 -DSECRET_HEADER='"Secret.hpp"' "-Iplugin/$version/linux/include" native/probe.cc \
    -o "bin/native-$version" $(pkg-config --cflags --libs libsecret-1 gio-2.0)
done

export NO_AT_BRIDGE=1 GTK_USE_PORTAL=0 LIBGL_ALWAYS_SOFTWARE=1
xvfb-run --auto-servernum python3 cases.py "$system" out/results.jsonl
