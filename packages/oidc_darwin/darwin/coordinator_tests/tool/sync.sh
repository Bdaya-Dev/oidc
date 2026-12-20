#!/usr/bin/env bash
# Copies the coordinator source into the test package (the copy is gitignored).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$here/Sources/OidcFlowCore"
cp "$here/../oidc_darwin/Sources/oidc_darwin/OidcFlowCoordinator.swift" "$here/Sources/OidcFlowCore/"
