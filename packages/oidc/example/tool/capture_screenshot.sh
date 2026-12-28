#!/usr/bin/env bash
# Photographs one window (or the device screen) for the screenshot workflow,
# and only once the expected thing is on it. Called by tool/screenshot_idp.dart
# with one argument, the shot name: provider-page is the provider's page in the
# browser, every other shot is the app.
#
#   CAPTURE_PLATFORM  linux | windows | android | ios   (required)
#   CAPTURE_DIR       where the PNGs go                  (required)
#   CAPTURE_TRIES     looks, one second apart, before giving up (default 30)
#
# iOS has no host-side way to read the screen: there the provider's page reports
# itself once it has rendered, and the test checks the app's widgets.
set -euo pipefail
name="$1"
: "${CAPTURE_PLATFORM:?}" "${CAPTURE_DIR:?}"
tries="${CAPTURE_TRIES:-30}"
mkdir -p "$CAPTURE_DIR"
out="$CAPTURE_DIR/$name.png"

# The window titles, and on Android what the accessibility tree must hold.
if [ "$name" = "provider-page" ]; then
  x_title='^Example sign-in'
  win_title='Example sign-in*'
  android_node='text="Continue as Demo User"'
else
  x_title='^example$'
  win_title='example'
  android_node='package="com.bdayadev.oidc.example"'
fi

case "$CAPTURE_PLATFORM" in
  linux)
    # Once the redirect has landed the browser window is only in the way.
    if [ "$name" = "signed-in" ]; then
      # 1 means no browser was running; anything else is a real failure.
      pkill -f google-chrome || [ "$?" -eq 1 ]
      sleep 1
    fi
    window=""
    for ((i = 0; i < tries; i++)); do
      # xdotool exits 1 while there is no such window.
      if ids="$(xdotool search --onlyvisible --name "$x_title")"; then
        window="${ids%%$'\n'*}"
        break
      fi
      sleep 1
    done
    if [ -z "$window" ]; then
      echo "no visible window titled $x_title" >&2
      exit 1
    fi
    sleep 1
    import -window "$window" "$out"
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
    powershell -NoProfile -ExecutionPolicy Bypass -File "$ps1" \
      "$(cygpath -w "$out")" -Title "$win_title" -Tries "$tries"
    ;;
  android)
    found=""
    for ((i = 0; i < tries; i++)); do
      # The dump fails while the screen is still moving. The old file is removed
      # first, so a failed dump cannot be read as the current screen.
      if adb shell 'rm -f /sdcard/shot-ui.xml && uiautomator dump /sdcard/shot-ui.xml' >/dev/null &&
        tree="$(adb exec-out cat /sdcard/shot-ui.xml)" &&
        [[ "$tree" == *"$android_node"* ]]; then
        found=1
        break
      fi
      sleep 1
    done
    if [ -z "$found" ]; then
      echo "the screen never held $android_node" >&2
      exit 1
    fi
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
