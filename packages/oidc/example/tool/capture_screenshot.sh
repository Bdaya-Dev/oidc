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
      # 1 means no browser was running; anything else is a real failure.
      pkill -f google-chrome || [ "$?" -eq 1 ]
      sleep 1
    fi
    import -window root "$out"
    ;;
  windows)
    if [ "$name" = "signed-in" ]; then
      for exe in msedge.exe chrome.exe; do
        # Only kill what is running, so a failed kill is still an error.
        running="$(tasklist //FI "IMAGENAME eq $exe" //NH)"
        case "$running" in
          *"$exe"*) taskkill //F //IM "$exe" ;;
        esac
      done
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
