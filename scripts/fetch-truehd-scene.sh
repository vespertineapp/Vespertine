#!/bin/zsh
# Download oadec's synthetic TrueHD Atmos scene for the optional object tests. The file was encoded with Dolby
# Encoding Engine and carries no redistribution terms of its own, so it is fetched from the pinned upstream
# revision instead of being kept in this repository. Usage: scripts/fetch-truehd-scene.sh [destination]
set -euo pipefail
revision=8f47ba17708561dd12dd1b47a92db77ca38af2b2
digest=d782d604093578e8c73a190e37ef7a6f7a4b5b7421cfaa274f9bfd406b026061
out=${1:-build/truehd-scene/authored-scene.mlp}
mkdir -p "$(dirname "$out")"
if [[ ! -f "$out" ]] || [[ "$(shasum -a 256 "$out" | cut -d' ' -f1)" != "$digest" ]]; then
  curl -fsSL --retry 2 -o "$out.part" \
    "https://raw.githubusercontent.com/blast1see/oadec/$revision/crates/oadec-cli/tests/fixtures/authored-scene.mlp"
  [[ "$(shasum -a 256 "$out.part" | cut -d' ' -f1)" == "$digest" ]] || { rm -f "$out.part"; echo "digest mismatch" >&2; exit 1; }
  mv "$out.part" "$out"
fi
echo "export VESPERTINE_TRUEHD_SCENE=\"$(cd "$(dirname "$out")" && pwd)/$(basename "$out")\""
