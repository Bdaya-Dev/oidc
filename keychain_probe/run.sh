#!/bin/bash
# Asks the keychain of an iOS simulator what it does, and the login keychain of
# this Mac when it asks the user. Every step reports, none stops the next.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
log="$here/probe.log"
exec > >(tee "$log") 2>&1

# There is no `timeout` on macOS.
limited() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }

echo "== system"
sw_vers
xcodebuild -version

echo "== iOS app: build"
id=com.example.probe.probeApp
cd "$work"
flutter create --platforms ios --org com.example.probe probe_app > create.log || tail -20 create.log
cd probe_app
flutter pub add ffi:^2.2.0 flutter_secure_storage:11.2.0 > pub.log || tail -20 pub.log
cp "$here"/common/*.dart "$here/app/main.dart" lib/
rm -rf test
cat "$here/app/probe_shim.swift" >> ios/Runner/AppDelegate.swift
limited 1200 flutter build ios --simulator --debug > build.log 2>&1 || {
  echo "PROBE-EXIT $? build"
  tail -40 build.log
}

echo "== iOS app: simulator"
device="$(xcrun simctl list devices available --json | python3 -c '
import json, re, sys
devices = json.load(sys.stdin)["devices"]
runtimes = [r for r in devices if "iOS" in r and any("iPhone" in d["name"] for d in devices[r])]
newest = max(runtimes, key=lambda r: [int(n) for n in re.findall(r"\d+", r)])
print(next(d["udid"] for d in devices[newest] if "iPhone" in d["name"]))
print(newest, file=sys.stderr)')"
xcrun simctl boot "$device"
limited 400 xcrun simctl bootstatus "$device" | tail -1
limited 120 xcrun simctl install "$device" build/ios/iphonesimulator/Runner.app ||
  echo "PROBE-EXIT $? install"

# Runs the app until it has written its last line.
launch() {
  local data file
  limited 120 xcrun simctl launch --terminate-running-process "$device" "$id" ||
    echo "PROBE-EXIT $? launch"
  data="$(xcrun simctl get_app_container "$device" "$id" data)"
  file=/dev/null
  for _ in $(seq 1 180); do
    file="$(find "$data" -name probe.log | head -1)"
    if [ -n "$file" ] && grep -q PROBE-END "$file"; then
      cat "$file"
      rm "$file"
      return
    fi
    sleep 1
  done
  echo "PROBE-EXIT the app did not finish"
  find "$data" -maxdepth 2
  [ -z "$file" ] || cat "$file"
  xcrun simctl io "$device" screenshot "$here/screen.png"
  xcrun simctl spawn "$device" log show --last 5m --style compact \
    --predicate 'process == "Runner"' | tail -60
  ls -t "$HOME/Library/Logs/DiagnosticReports" | head -5
}

echo "== iOS app: first run"
launch
echo "== iOS app: second run"
launch
echo "== iOS app: after a new installation"
xcrun simctl uninstall "$device" "$id"
xcrun simctl install "$device" build/ios/iphonesimulator/Runner.app
launch
xcrun simctl shutdown "$device"

echo "== login keychain of its own"
keychain="$HOME/Library/Keychains/probe.keychain-db"
security create-keychain -p probe "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p probe "$keychain"
security list-keychains -d user -s "$keychain"
security default-keychain -d user -s "$keychain"
cp "$here"/common/*.dart "$here/cli/bin/"
(cd "$here/cli" && dart pub get > /dev/null && dart compile exe bin/cli.dart -o "$work/cli")
for name in A B; do
  mkdir "$work/$name"
  cp "$work/cli" "$work/$name/Probe$name"
  codesign -f -s - -i "com.example.probe.$name" "$work/$name/Probe$name"
done
A="$work/A/ProbeA" B="$work/B/ProbeB"
run() { limited 20 "$@" || echo "PROBE-EXIT $? ${*:2}"; }

echo "== may the system ask? Another app looks for an item"
run "$A" A add probe x
run "$B" B list probe x
run "$B" B contains probe x
security lock-keychain "$keychain"
echo "== the same with a locked keychain"
run "$B" "B, locked" list probe x
run "$B" "B, locked" contains probe x
run "$B" "B, locked" contains probe y
echo "== last, what should ask and get no answer"
security unlock-keychain -p probe "$keychain"
run "$B" B read probe x
echo "== end"
