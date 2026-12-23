#!/usr/bin/env bash
# Photographs the screen the app and its browser share, for the screenshot
# workflow. Called by tool/screenshot_idp.dart with one argument, the shot name.
#
#   CAPTURE_PLATFORM  linux | windows | android | ios   (required)
#   CAPTURE_DIR       where the PNGs go                  (required)
set -euo pipefail
name="$1"
: "${CAPTURE_PLATFORM:?}" "${CAPTURE_DIR:?}"
mkdir -p "$CAPTURE_DIR"
out="$CAPTURE_DIR/$name.png"

case "$CAPTURE_PLATFORM" in
  linux)
    # Once the redirect has landed the browser window is only in the way.
    if [ "$name" = "signed-in" ]; then
      pkill -f google-chrome || true
      sleep 1
    fi
    import -window root "$out"
    ;;
  windows)
    if [ "$name" = "signed-in" ]; then
      taskkill //F //IM msedge.exe //IM chrome.exe >/dev/null 2>&1 || true
      sleep 1
    fi
    ps1="$(cygpath -w "$(dirname "$0")/capture_screenshot.ps1")"
    powershell -NoProfile -ExecutionPolicy Bypass -File "$ps1" "$(cygpath -w "$out")"
    ;;
  android)
    adb exec-out screencap -p >"$out"
    ;;
  ios)
    xcrun simctl io booted screenshot --type=png "$out"
    ;;
  *)
    echo "unknown CAPTURE_PLATFORM '$CAPTURE_PLATFORM'" >&2
    exit 64
    ;;
esac
test -s "$out"
