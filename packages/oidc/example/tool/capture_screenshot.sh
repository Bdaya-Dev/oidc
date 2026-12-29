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

# The window titles, and on Android the focused window.
if [ "$name" = "provider-page" ]; then
  x_title='^Example sign-in'
  win_title='Example sign-in*'
  # The page reported its own rendering; this rules out another activity
  # over it, such as Chrome's first-run screen.
  android_focus='com.android.chrome/'
else
  x_title='^example$'
  win_title='example'
  android_focus='com.bdayadev.oidc.example/'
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
    # Not uiautomator: the running Patrol test owns the one UiAutomation
    # connection, and a second one is killed.
    focus=""
    for ((i = 0; i < tries; i++)); do
      windows="$(adb shell dumpsys window)"
      # No line at all is one more look, not an error of its own.
      if ! focus="$(grep -F -m 1 'mCurrentFocus=' <<<"$windows")"; then
        focus=""
      fi
      [[ "$focus" == *"$android_focus"* && "$focus" != *FirstRun* ]] && break
      focus=""
      sleep 1
    done
    if [ -z "$focus" ]; then
      echo "$android_focus never had the focus: ${windows:0:200}" >&2
      exit 1
    fi
    if [ "$name" = "provider-page" ]; then
      # A loaded page can still be blank on the screen. Wait for the pixels of
      # its button (#3f51b5 in tool/screenshot_idp.dart): without -p the
      # screen comes as raw RGBA.
      button="$(printf '\x3f\x51\xb5\xff%.0s' {1..16})"
      drawn=""
      for ((i = 0; i < tries; i++)); do
        adb exec-out screencap >"$out.raw"
        if LC_ALL=C grep -q -a -F "$button" "$out.raw"; then
          drawn=1
          break
        fi
        sleep 1
      done
      rm "$out.raw"
      if [ -z "$drawn" ]; then
        echo "the provider's button never appeared on the screen" >&2
        exit 1
      fi
    fi
    # A clean status bar (SystemUI demo mode): fixed clock, full battery, no
    # notification icons. Set before every shot, because the mode does not
    # last the whole run on the emulator.
    demo() { adb shell am broadcast -a com.android.systemui.demo -e command "$@" >/dev/null; }
    # SystemUI takes both the setting and the broadcasts some time after adb
    # returns, and drops a command while the mode is not allowed yet
    # (DemoModeController in AOSP). So wait for its own state, allowed first,
    # then entered.
    state=""
    for ((i = 0; i <= tries; i++)); do
      state="$(adb shell dumpsys activity service com.android.systemui/.SystemUIService DemoModeController)"
      [[ "$state" == *isInDemoMode=true* ]] && break
      if ((i == tries)); then
        printf 'the status bar never entered demo mode:\n%s\n' "$state" >&2
        exit 1
      fi
      if [[ "$state" == *isDemoModeAllowed=true* ]]; then
        demo enter
      else
        adb shell settings put global sysui_demo_allowed 1
      fi
      sleep 1
    done
    demo clock -e hhmm 1200
    demo battery -e level 100 -e plugged false
    demo network -e mobile hide
    demo notifications -e visible false
    sleep 1 # repaint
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
