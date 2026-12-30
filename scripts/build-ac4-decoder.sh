#!/bin/zsh
# Rebuild the Mac AC-4, TrueHD Atmos and JOC decoders. Requires Xcode, Python 3.12+ and Rust (tested with 1.101.0,
# rustup target add aarch64-apple-darwin x86_64-apple-darwin). No Rust dependency at app build time.
set -euo pipefail
cd "$(dirname "$0")/.."
# MacinDecode-AC4-Core v0.3.0 (tag v0.3.0, tree 023e1e4e86de7eb516515a9b9faf3871d5e171d0).
revision=adc69b032d9aa9d6f19b96d3564e6d7df4288c7c
# VESPERTINE_AC4_CORE_URL: any git remote that serves this revision, such as a local clone.
core_url=${VESPERTINE_AC4_CORE_URL:-https://github.com/SakuzyPeng/MacinDecode-AC4-Core.git}
oadec_revision=8f47ba17708561dd12dd1b47a92db77ca38af2b2
# SHA-256 of GitHub's source archives (archive/<revision>.tar.gz) for both revisions. scripts/publish.sh checks
# them and attaches the archives, with the OpenJOC crates from Cargo.lock, to every release.
core_archive_sha256=a468ebc5fef8e11f679bd05f4f1f313d01dbd5d8bca1698a0a6d5d21b228d6d3
oadec_archive_sha256=31979ec5fc9bd2cde6b4ff2bc18ff3ddd71fd33a4e5b20f530963ed269687d12
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R scripts/ac4/{Cargo.toml,Cargo.lock,src,examples} "$work/"
(
  cd "$work"
  git init -q oadec
  git -C oadec fetch -q --depth 1 https://github.com/blast1see/oadec.git "$oadec_revision"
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
