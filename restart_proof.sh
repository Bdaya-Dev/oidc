#!/usr/bin/env bash
# The restart test has to pass with the change and to fail without it, and then
# only for a keyring without a password.
set -euo pipefail
bundles="$1"
run() { xvfb-run --auto-servernum /usr/bin/python3 "$bundles/keyring_restart.py" "$bundles/$1/example" | tee "$1.txt"; }
run fixed
if run unfixed; then
  echo "::error::the test passes without the change"
  exit 1
fi
diff <(grep '^keyring' unfixed.txt) - <<'EXPECTED'
keyring without a password, save: FAILED
keyring without a password, save-plaintext: FAILED
keyring with a password, save: ok
keyring with a password, save-plaintext: ok
EXPECTED
