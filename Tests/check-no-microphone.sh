#!/bin/bash
# Fails if any of the given programs refers to a system interface that can
# record sound. Reads the files only; never runs them. Undefined symbols are the
# ones a program takes from the system, so test stand-ins that share a name with
# a system type do not count.
# usage: Tests/check-no-microphone.sh <program or library>...
set -euo pipefail
[ "$#" -gt 0 ] || { echo "usage: $0 <program or library>..." >&2; exit 2; }
FORBIDDEN='AVAudioEngine|AVCapture|AudioUnit|AudioQueue|AVAudioInputNode|AVAudioIONode|AVAudioSinkNode|AVAudioRecorder|AVAudioApplication|AudioComponentInst|AudioOutputUnit|AudioDeviceStart|AudioDeviceCreateIOProc|AudioHardwareCreate|AUGraph|SCStream'
for program in "$@"; do
  symbols="$(nm -u "$program")"
  libraries="$(otool -L "$program")"
  [ -n "$symbols" ] || { echo "No symbols to check in $program" >&2; exit 1; }
  if found="$(grep -E "$FORBIDDEN" <<< "$symbols"$'\n'"$libraries")"; then
    echo "$program can record sound:" >&2
    echo "$found" >&2
    exit 1
  fi
  echo "No microphone interface: $(basename "$program")" >&2
done
