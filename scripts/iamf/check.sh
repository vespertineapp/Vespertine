#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Run from the repository root with the local test directory and a scratch directory.
set -euo pipefail
export VESPERTINE_CI_NO_AUDIO=1
suite=$1
work=$2
mkdir -p "$work"
src=Packages/VespertineKit/Sources
vendor=Packages/VespertineKit/Vendor/FFmpegDCA.xcframework/macos-arm64_x86_64
cp "$src/CVespertineDTS/include/CVespertineIAMF.h" "$work/"
echo 'module CVespertineDTS { header "CVespertineIAMF.h" export * }' > "$work/module.modulemap"
clang -O2 -I"$vendor/Headers" -I"$src/CVespertineDTS/include" -c "$src/CVespertineDTS/vespertine_iamf.c" -o "$work/packet.o"
swiftc -swift-version 6 -strict-concurrency=complete -O -whole-module-optimization -j 2 \
    -I "$work" "$src"/VespertineAudio/IAMF/*.swift scripts/iamf/*.swift "$work/packet.o" "$vendor/libffmpegdca.a" -o "$work/check"
"$work/check" "$suite"
"$work/check" "$suite" test_ > "$work/references.tsv"
awk -F '\t' 'NR > 1 {n[$11]++} END {
    for (key in n) print key, n[key]
    if (n["fail"] || !n["pass"]) exit 1
}' "$work/references.tsv"
