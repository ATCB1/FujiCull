#!/usr/bin/env bash
set -euo pipefail

# Runs the test suite. On a Mac with only the Command Line Tools (no Xcode), SwiftPM does not look in the
# folder that holds Swift Testing's macro plug-in, so point the compiler at it.
#
# Usage: ./scripts/test.sh [swift test arguments, e.g. --filter SafetyTests]

cd "$(dirname "${BASH_SOURCE[0]}")/.."

EXTRA_ARGS=()
PLUGIN_DIR="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
if [[ -d "$PLUGIN_DIR" ]]; then
  EXTRA_ARGS=(-Xswiftc -plugin-path -Xswiftc "$PLUGIN_DIR")
fi

swift test ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} "$@"
