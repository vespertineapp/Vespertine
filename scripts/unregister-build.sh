#!/bin/zsh
# Takes a built copy of the app out of Launch Services, so it doesn't pile up in Finder's Open With menu next to the
# installed Vespertine. Nothing is deleted, and opening the copy registers it again.
#
#   scripts/unregister-build.sh <path to the .app>
#
# The Vespertine scheme runs this after every build and test; scripts that copy the app elsewhere run it on the copy.
# Never fails a build. Copies in an Applications folder are installed ones and are left alone.
app=${1:-}
[[ -n $app && -d $app ]] || exit 0
app=${app:A}
[[ $app == *.app && $app != /Applications/* && $app != $HOME/Applications/* ]] || exit 0
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[[ -x $lsregister ]] && "$lsregister" -u "$app" >/dev/null 2>&1
exit 0
