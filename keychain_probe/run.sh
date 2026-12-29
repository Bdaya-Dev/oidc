#!/bin/bash
# Asks the keychains of this Mac and of an iOS simulator what they do. Every
# step reports, none stops the next.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
log="$here/probe.log"
exec > >(tee "$log") 2>&1

# There is no `timeout` on macOS.
limited() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }
run() { limited 90 "$@" || echo "PROBE-EXIT $? $*"; }

echo "== system"
sw_vers
csrutil status

echo "== a keychain of its own"
# In this folder, because an app in the sandbox can open it nowhere else.
keychain="$HOME/Library/Keychains/probe.keychain-db"
security create-keychain -p probe "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p probe "$keychain"
security list-keychains -d user -s "$keychain"
security default-keychain -d user -s "$keychain"

echo "== command line"
cp "$here"/common/*.dart "$here/cli/bin/"
(cd "$here/cli" && dart pub get && dart compile exe bin/cli.dart -o "$work/cli")
mkdir -p "$work/a" "$work/a2" "$work/b" "$work/p"
cp "$work/cli" "$work/a/ProbeA"
cp "$work/cli" "$work/a2/ProbeA"
cp "$work/cli" "$work/b/ProbeB"
cp "$work/cli" "$work/p/ProbeP"
codesign -f -s - -i com.example.probe.a "$work/a/ProbeA"
codesign -f -s - -i com.example.probe.a2 "$work/a2/ProbeA"
codesign -f -s - -i com.example.probe.b "$work/b/ProbeB"
A="$work/a/ProbeA" A2="$work/a2/ProbeA" B="$work/b/ProbeB" P="$work/p/ProbeP"

run "$A" A info
run "$A" A calls-login
run "$A" A calls-protected
run "$A" A sizes-login
run "$A" A isolates-login
run "$A" A isolates-login-locked

for kind in count count-locked; do
  echo "== four processes, $kind"
  run "$A" A start
  run "$A" watcher watch &
  for i in 1 2 3 4; do run "$A" "process $i" $kind & done
  # Not a bare `wait`: that would also wait for tee.
  wait $(jobs -p)
  run "$A" A end
done

echo "== another app, and a new build of the same one"
run "$A" A add shared oidc.x
for command in list read replace; do
  run "$A2" "A, new build" $command shared oidc.x
  run "$B" B $command shared oidc.x
done
run "$B" B delete shared oidc.x
run "$A" "A after B" list shared
run "$A2" "A, new build" delete shared oidc.x
run "$A" "A after its new build" list shared

echo "== a locked keychain"
run "$A" A add locked x
security lock-keychain "$keychain"
for command in list read replace add delete; do
  run "$A" "locked" $command locked x
done
run "$A" "locked, no item" read locked y
security unlock-keychain -p probe "$keychain"
run "$A" "unlocked" list locked

echo "== entitlement for the data protection keychain, without a team"
cat > "$work/p.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>keychain-access-groups</key><array><string>com.example.probe</string></array>
</dict></plist>
EOF
codesign -f -s - -i com.example.probe.p --entitlements "$work/p.entitlements" "$P"
run "$P" P calls-protected
run "$P" P isolates-protected
run "$P" P sizes-protected

echo "== app"
cd "$work"
flutter create --platforms ios,macos --org com.example.probe probe_app > create.log || tail -20 create.log
cd probe_app
flutter pub add ffi:^2.2.0 flutter_secure_storage:11.2.0 \
  'dev:integration_test:{"sdk":"flutter"}' > pub.log || tail -20 pub.log
cp "$here"/common/*.dart lib/
mkdir -p integration_test
cp "$here/app/probe_test.dart" integration_test/
cat "$here/app/probe_shim.swift" >> ios/Runner/AppDelegate.swift

echo "== macOS app"
limited 900 flutter test integration_test/probe_test.dart -d macos -r expanded ||
  echo "PROBE-EXIT $? macos app"

echo "== iOS app"
device="$(xcrun simctl list devices available --json | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(d["udid"] for runtime in sorted(devices, reverse=True)
           if "iOS" in runtime for d in devices[runtime] if "iPhone" in d["name"]))')"
xcrun simctl boot "$device"
limited 300 xcrun simctl bootstatus "$device" -b | tail -1
limited 1200 flutter test integration_test/probe_test.dart -d "$device" -r expanded ||
  echo "PROBE-EXIT $? ios app"
echo "== end"
