#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Compare both carrier modes with the original bytes. Never opens an audio device.
set -euo pipefail
if (( $# == 0 )); then
  echo "usage: $0 track.m4a [...]" >&2
  exit 2
fi
here=${0:A:h}
kit="$here/../Packages/VespertineKit"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun clang -O2 -Wall -Wextra -I"$kit/Sources/CVespertineDTS/include" "$here/ac4/check-carrier.c" \
    "$kit/Vendor/VespertineAC4.xcframework/macos-arm64_x86_64/libvespertine_ac4.a" -o "$work/check"
for track in "$@"; do
  ffprobe -loglevel error -select_streams a:0 -show_entries packet=pos,size -of csv=p=0 "${track:a}" > "$work/index"
  for factor in 1 4; do
    "$work/check" "$track" "$factor" < "$work/index"
  done
done
