#!/bin/bash
# Inspects a test program for microphone interfaces, then runs it in a macOS
# sandbox that denies the microphone and all network access.
# usage: Tests/run-isolated.sh <program> [arguments]...
set -euo pipefail
"$(dirname "$0")/check-no-microphone.sh" "$1"
exec /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny device-microphone)(deny network*)' "$@"
