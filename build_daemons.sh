#!/usr/bin/env bash
# Builds gnome-keyring 51.1 twice from the same tree: as released, and with one
# line changed so that the unencrypted file format escapes a secret on writing,
# as it already unescapes it on reading.
set -euo pipefail
out="$1"
work="$(mktemp -d)"
mkdir -p "$out"
git clone -q --depth 1 --branch 51.1 https://gitlab.gnome.org/GNOME/gnome-keyring.git "$work/src"
cd "$work/src"
meson setup build -Dsystemd=disabled -Dpam=false -Dmanpage=false -Dselinux=disabled -Dssh-agent=false
ninja -C build
daemon="$(find build/daemon -maxdepth 1 -type f -name gnome-keyring-daemon)"
cp "$daemon" "$out/released"

file=pkcs11/secret-store/gkm-secret-textual.c
before='g_key_file_set_value (file, identifier, "secret", (gchar\*)secret);'
after='g_key_file_set_string (file, identifier, "secret", (gchar*)secret);'
test "$(grep -c "$before" "$file")" = 1
sed -i "s/$before/$after/" "$file"
git diff
ninja -C build
cp "$daemon" "$out/escaped"
if cmp -s "$out/released" "$out/escaped"; then
  echo "the change made no difference to the binary" >&2
  exit 1
fi
