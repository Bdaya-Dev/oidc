#!/usr/bin/env bash
# Repro/regression harness for Bdaya-Dev/oidc#503 (iOS: chained ASWebAuthenticationSession).
# CI runs the same tests through patrol_test/chain_503_test.dart (ios job, light shard); this script is the local flutter-drive route.
# Usage: tool/repro_503.sh <SIM_UDID>   (env: CHAIN_ROUNDS=5 CHAIN_WAIT_S=20 CHAIN_STANDARD=false OUT=build/repro503)
# Exit 0 = every end-session -> authorize chain completed (bug absent / fixed).
# Exit non-zero = a Future hung (bug reproduced) or the build failed.
# It builds with `flutter build ios --simulator` and runs `flutter drive --use-application-binary`
# instead of `flutter test`, which fails to resolve build settings when the installed
# CoreSimulator is older than the one Xcode expects.
set -u
export PATH="$PATH:/opt/homebrew/bin"   # CocoaPods from Homebrew; flutter must already be on PATH
export LANG=en_US.UTF-8
cd "$(dirname "$0")/.."
UDID="${1:?usage: repro_503.sh <sim-udid>}"
OUT="${OUT:-build/repro503}"; mkdir -p "$OUT"
ROUNDS="${CHAIN_ROUNDS:-14}"
STANDARD="${CHAIN_STANDARD:-false}"
if [ "$STANDARD" = true ]; then WAIT="${CHAIN_WAIT_S:-60}"; else WAIT="${CHAIN_WAIT_S:-20}"; fi
DEFS=(--dart-define=CHAIN_ROUNDS="$ROUNDS" --dart-define=CHAIN_WAIT_S="$WAIT" --dart-define=CHAIN_STANDARD="$STANDARD" --dart-define=CHAIN_GAPS="${CHAIN_GAPS:-0,100,300}" --dart-define=STUB_DELAY_MS="${STUB_DELAY_MS:-0}")
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1
nice -n 10 flutter build ios --simulator --debug -t integration_test/chain_503_test.dart "${DEFS[@]}" \
  > "$OUT/build.txt" 2>&1 || { tail -20 "$OUT/build.txt"; echo "exit=2 (build failed)"; exit 2; }
xcrun simctl terminate "$UDID" com.bdayadev.oidc.example 2>/dev/null || true
: > "$OUT/simlog.txt"
xcrun simctl spawn "$UDID" log stream --level debug --style compact \
  --predicate 'eventMessage CONTAINS "being dismissed" OR eventMessage CONTAINS "Attempt to present" OR eventMessage CONTAINS "chain503" OR eventMessage CONTAINS "[stub]" OR eventMessage CONTAINS "SFAuthenticationViewController"' \
  > "$OUT/simlog.txt" 2>&1 &
LOGPID=$!
nice -n 10 flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/chain_503_test.dart -d "$UDID" \
  --use-application-binary=build/ios/iphonesimulator/Runner.app "${DEFS[@]}" \
  2>&1 | tee "$OUT/drive.txt"
RC=${PIPESTATUS[0]}
sleep 2; kill $LOGPID 2>/dev/null
echo "== timeline (sim log)"; grep -a -E "chain503|\[stub\]|Attempt to present|being dismissed" "$OUT/simlog.txt" | grep -v Filtering | cut -c1-260
echo "== 'Attempt to present ... being dismissed' hits: $(grep -a -v Filtering "$OUT/simlog.txt" | grep -a -c 'Attempt to present')"
REFUSED=$(grep -a -v Filtering "$OUT/simlog.txt" | grep -a -c -E "being dismissed|while a presentation is in progress")
echo "refused presentations (UIKit \"being dismissed\" lines): $REFUSED"
# On iOS 26.5 the refused sheet is retried by SafariViewService and the Future still completes, so the
# hang itself did not reproduce; the refusal line is the reliable red/green signal (STRICT_LOG=0 to ignore).
if [ "$RC" -eq 0 ] && [ "${STRICT_LOG:-1}" = 1 ] && [ "$REFUSED" -gt 0 ]; then RC=3; fi
echo "exit=$RC (0 = clean; 1 = Future hung/test failed; 2 = build failed; 3 = presentation refused)"; exit $RC
