#!/bin/zsh
# Only the two checkout staging destinations and Xcode's own build products
# are disposable registrations. Custom output paths are deliberately skipped.
app=${1:-}
[[ -d $app && ! -L $app ]] || exit 0
root=${0:A:h:h}
app=${app:a}
[[ $app == ${app:A} && $app != */Applications/* ]] || exit 0
dir=${app:h}
info="$app/Contents/Info.plist"
[[ -f $info && $info == ${info:A} ]] || exit 0
bundle=$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$info" 2>/dev/null) || exit 0
case "$bundle/${app:t}" in
  org.szeremeta.Vespertine.roomtest/'Vespertine Room Test.app')
    [[ $dir == "$root/build/RoomTest" ]] || exit 0 ;;
  org.szeremeta.Vespertine/Vespertine.app|org.szeremeta.Vespertine.dev/Vespertine.app)
    if [[ $dir != "$root/build/Release" ]]; then
      [[ -n ${TARGET_BUILD_DIR:-} && -n ${BUILD_DIR:-} && ${SRCROOT:A} == "$root" ]] || exit 0
      [[ $dir == ${TARGET_BUILD_DIR:A} && ${dir:h} == ${BUILD_DIR:A} ]] || exit 0
      [[ $dir == "$HOME/Library/Developer/Xcode/DerivedData/"Vespertine-*/Build/Products/(Debug|Release) ||
         $dir == "$root/build/"*/Build/Products/(Debug|Release) ]] || exit 0
    fi ;;
  *) exit 0 ;;
esac
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[[ -x $lsregister ]] || exit 0
"$lsregister" -u "$app" >/dev/null 2>&1 || true
