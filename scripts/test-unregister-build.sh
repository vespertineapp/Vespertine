#!/bin/zsh
# Exercise a private copy with a recorder in place of Launch Services.
set -euo pipefail
# The real path: the helper refuses paths that go through a symlink, and macOS's /var is one.
work=$(mktemp -d)
work=${work:A}
trap 'rm -rf "$work"' EXIT
repo="$work/checkout with spaces"
mkdir -p "$repo/scripts" "$repo/build/Release" "$repo/build/RoomTest"
export CALLED="$work/called"
cat > "$work/record" <<'STUB'
#!/bin/zsh
print -r -- "$@" >> "$CALLED"
exit 1
STUB
chmod +x "$work/record"
helper="$repo/scripts/unregister-build.sh"
sed 's|^lsregister=.*|lsregister=$STUB|' "${0:A:h}/unregister-build.sh" > "$helper"
grep -q '^lsregister=\$STUB$' "$helper"
if grep -q '/System/Library/' "$helper"; then exit 2; fi
export STUB="$work/record"
make_product() {
  mkdir -p "$1/Contents"
  plutil -create xml1 "$1/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string "$2" "$1/Contents/Info.plist"
}
expect_call() {
  : > "$CALLED"
  zsh "$helper" "$1"
  if [[ "$(<"$CALLED")" != "$2" ]]; then
    print -u2 -- "unexpected registration call for $1"
    exit 1
  fi
}
app="$repo/build/Release/Vespertine.app"
room="$repo/build/RoomTest/Vespertine Room Test.app"
other="$repo/build/Release/Other.app"
outside="$work/custom install/Vespertine.app"
make_product "$app" org.szeremeta.Vespertine
make_product "$room" org.szeremeta.Vespertine.roomtest
make_product "$other" example.other
make_product "$outside" org.szeremeta.Vespertine
expect_call "$app" "-u $app"
expect_call "$room" "-u $room"
expect_call "$repo/build" ""
expect_call "$other" ""
expect_call "$outside" ""
mv "$app" "$repo/hidden.app"
ln -s "$outside" "$app"
expect_call "$app" ""
unlink "$app"
make_product "$app" example.other
expect_call "$app" ""
mkdir -p "$repo/build/Applications"
mv "$repo/hidden.app" "$repo/build/Applications/Vespertine.app"
expect_call "$repo/build/Applications/Vespertine.app" ""
export SRCROOT="$repo"
export BUILD_DIR="$repo/build/DebugDerived/Build/Products"
export TARGET_BUILD_DIR="$BUILD_DIR/Debug"
dev="$TARGET_BUILD_DIR/Vespertine.app"
make_product "$dev" org.szeremeta.Vespertine.dev
expect_call "$dev" "-u $dev"
TARGET_BUILD_DIR="$BUILD_DIR/Release"
expect_call "$dev" ""
mv "$work/record" "$work/absent"
expect_call "$room" ""
print -- '11 registration checks passed'
