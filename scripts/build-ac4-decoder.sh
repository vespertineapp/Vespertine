#!/bin/zsh
# Rebuild the Mac AC-4 decoder. Requires Xcode, Python 3.12+ and Rust (tested with 1.101.0,
# rustup target add aarch64-apple-darwin x86_64-apple-darwin). No Rust dependency at app build time.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=09199847d32f754917f538a57d70c0128a928e5b
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R scripts/ac4/{Cargo.toml,Cargo.lock,src} "$work/"
(
  cd "$work"
  git init -q core
  git -C core fetch -q --depth 1 https://github.com/SakuzyPeng/MacinDecode-AC4-Core.git "$revision"
  git -C core checkout -q --detach "$revision"
  python3 -m venv env
  source env/bin/activate
  python3 -m pip install -q -r core/scripts/requirements-spec.txt
  # The upstream manifest pins and verifies the ETSI inputs. Keep them out of the checkout.
  (cd core && python3 scripts/fetch_specs.py && python3 scripts/generate_spec_tables.py)
  export MACOSX_DEPLOYMENT_TARGET=14.0
  cargo test --release --locked
  for cpu in aarch64 x86_64; do
    cargo build --release --locked --target "$cpu-apple-darwin"
  done
  lipo -create target/*-apple-darwin/release/libvespertine_ac4.a -output libvespertine_ac4.a
  xcodebuild -create-xcframework -library libvespertine_ac4.a -output VespertineAC4.xcframework
)
out=Packages/VespertineKit/Vendor/VespertineAC4.xcframework
rm -rf "$out"
mv "$work/VespertineAC4.xcframework" "$out"
cp "$work/core/LICENSE" App/Licenses/MacinDecode-AC4-Core.txt
