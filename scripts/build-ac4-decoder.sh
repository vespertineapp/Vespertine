#!/bin/zsh
# Rebuild the Mac AC-4, TrueHD Atmos and JOC decoders. Requires Xcode, Python 3.12+ and Rust (tested with 1.101.0,
# rustup target add aarch64-apple-darwin x86_64-apple-darwin). No Rust dependency at app build time.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=09199847d32f754917f538a57d70c0128a928e5b
# Upstream rewrote its history on 30 December 2026; this revision is no longer on GitHub. Point
# VESPERTINE_AC4_CORE_URL at a copy that holds it (tree ef40ae787f01401ec89b0484333dd9e0e58a08b2).
core_url=${VESPERTINE_AC4_CORE_URL:-https://github.com/SakuzyPeng/MacinDecode-AC4-Core.git}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R scripts/ac4/{Cargo.toml,Cargo.lock,src,examples} "$work/"
(
  cd "$work"
  git init -q oadec
  git -C oadec fetch -q --depth 1 https://github.com/blast1see/oadec.git 8f47ba17708561dd12dd1b47a92db77ca38af2b2
  git -C oadec checkout -q --detach FETCH_HEAD
  git init -q core
  git -C core fetch -q --depth 1 "$core_url" "$revision"
  git -C core checkout -q --detach "$revision"
  python3 -m venv env
  source env/bin/activate
  python3 -m pip install -q -r core/scripts/requirements-spec.txt
  # The upstream manifest pins and verifies the ETSI inputs. Keep them out of the checkout.
  (cd core && python3 scripts/fetch_specs.py && python3 scripts/generate_spec_tables.py)
  export MACOSX_DEPLOYMENT_TARGET=14.0
  # Keep local user names and temporary build paths out of decoder diagnostics.
  export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo --remap-path-prefix=$work=/src"
  if [[ "${1:-}" == --ims-tool ]]; then
    cargo build --release --locked --example ims
    exit 0
  fi
  cargo test --release --locked
  for cpu in aarch64 x86_64; do
    cargo build --release --locked --target "$cpu-apple-darwin"
  done
  lipo -create target/*-apple-darwin/release/libvespertine_ac4.a -output libvespertine_ac4.a
  xcodebuild -create-xcframework -library libvespertine_ac4.a -output VespertineAC4.xcframework
)
if [[ "${1:-}" == --ims-tool ]]; then
  mkdir -p build
  cp "$work/target/release/examples/ims" build/vespertine-ims
  exit 0
fi
out=Packages/VespertineKit/Vendor/VespertineAC4.xcframework
rm -rf "$out"
mv "$work/VespertineAC4.xcframework" "$out"
cp "$work/core/LICENSE" App/Licenses/MacinDecode-AC4-Core.txt
