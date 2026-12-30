#!/bin/zsh
# Collects the exact sources the AC-4, TrueHD object and JOC decoder archive was built from, for a release to attach:
#
#   scripts/decoder-sources.sh <commit> <folder>
#
# Reads the pins from <commit>'s scripts/build-ac4-decoder.sh and scripts/ac4/Cargo.lock: GitHub's source archives of
# the MacinDecode-AC4-Core and oadec revisions, and the OpenJOC crate files. Each file is downloaded unless it is
# already in <folder>, then checked against its SHA-256. Prints one path per line; prints nothing and fails if any
# file is missing or differs. If an upstream is gone, put the file from an earlier release into <folder>.
set -euo pipefail
cd "$(dirname $0)/.."
commit=${1:?usage: scripts/decoder-sources.sh <commit> <folder>}
folder=${2:?usage: scripts/decoder-sources.sh <commit> <folder>}
script=$(git show "${commit}:scripts/build-ac4-decoder.sh")
lock=$(git show "${commit}:scripts/ac4/Cargo.lock")
pin() { print -r -- "$script" | sed -n "s/^$1=//p"; }
mkdir -p "$folder"

files=()
fetch() {  # fetch <file name> <url> <sha256>
  local file="$folder/$1"
  [[ $3 =~ '^[0-9a-f]{64}$' ]] || { print -u2 "No SHA-256 pinned for $1 at $commit."; exit 1; }
  [[ -f $file ]] || curl -sSfL "$2" -o "$file" || { print -u2 "Can't download $2."; rm -f "$file"; exit 1; }
  print "$3  $file" | shasum -a 256 -c - >/dev/null \
    || { print -u2 "$file doesn't match the SHA-256 pinned at $commit."; exit 1; }
  files+=("$file")
}

core=$(pin revision) oadec=$(pin oadec_revision)
fetch "MacinDecode-AC4-Core-$core.tar.gz" \
  "https://github.com/SakuzyPeng/MacinDecode-AC4-Core/archive/$core.tar.gz" "$(pin core_archive_sha256)"
fetch "oadec-$oadec.tar.gz" "https://github.com/blast1see/oadec/archive/$oadec.tar.gz" "$(pin oadec_archive_sha256)"

# OpenJOC comes from crates.io. Cargo.lock holds each crate file's SHA-256, the one Cargo checked when it built.
crates=( $(print -r -- "$lock" | awk '
  /^\[\[package\]\]/ { name = version = "" }
  /^name = /     { gsub(/"/, "", $3); name = $3 }
  /^version = /  { gsub(/"/, "", $3); version = $3 }
  /^checksum = / { gsub(/"/, "", $3); if (name ~ /^openjoc-/) print name, version, $3 }') )
(( ${#crates} >= 3 )) || { print -u2 "No OpenJOC crates in Cargo.lock at $commit."; exit 1; }
for name version sha in "${crates[@]}"; do
  fetch "$name-$version.crate" "https://static.crates.io/crates/$name/$name-$version.crate" "$sha"
done
print -l -- "${files[@]}"
