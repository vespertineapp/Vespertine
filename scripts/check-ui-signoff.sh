#!/bin/zsh
# Refuses to publish a release that changes how the Mac app looks or responds to clicks unless the owner tested that
# exact DMG by hand and signed it off (#602: PR #594 changed sidebar clicks, shipped in 1.4.5 on unit tests alone, and
# split each sidebar row into two different behaviours).
#
#   scripts/check-ui-signoff.sh <version> <built-commit> <dmg-sha256>
#
# UI change = since the previous release tag, any file under App/Sources/Views or App/Sources/Theme changed, or any
# App/Sources change adds or removes a line using SwiftUI interaction or layout APIs (gestures, taps, hit areas,
# selection, focus, keyboard, hover, drag, menus, navigation paths).
# Sign-off = a file "$VESPERTINE_SIGNOFF_DIR/<version>" (default ~/.vespertine-signoff) whose first word is the
# sha256 of the DMG being published. A different DMG (rebuilt after the test) needs a new sign-off.
set -euo pipefail
cd "$(dirname $0)/.."
version=${1:?usage: check-ui-signoff.sh <version> <built-commit> <dmg-sha256>}
built=${2:?built commit}
dmg_sha=${3:?dmg sha256}
dir=${VESPERTINE_SIGNOFF_DIR:-$HOME/.vespertine-signoff}

prev=$(git describe --tags --abbrev=0 --match 'v[0-9]*' "$built^" 2>/dev/null || true)
[[ -n $prev ]] || { print -u2 "check-ui-signoff: no earlier release tag before $built; treating as a UI change."; }
range=${prev:+$prev..}$built

ui_files=( ${(f)"$(git diff --name-only ${prev:-$(git hash-object -t tree /dev/null)} $built -- App/Sources/Views App/Sources/Theme 2>/dev/null)"} )
api='(Gesture|onTap|onClick|contentShape|allowsHitTesting|simultaneousGesture|highPriorityGesture|selection|onKeyPress|focus|onHover|onDrag|onDrop|contextMenu|NavigationStack|NavigationSplitView|navigationDestination|\.path\b|List\()'
api_lines=$(git diff ${prev:-$(git hash-object -t tree /dev/null)} $built -- App/Sources 2>/dev/null | grep -E '^[+-][^+-]' | grep -cE "$api" || true)

if (( ${#ui_files} == 0 && api_lines == 0 )) && [[ -n $prev ]]; then
  print "check-ui-signoff: no UI or interaction changes since $prev; no hand-test sign-off needed."
  exit 0
fi

print "check-ui-signoff: $range changes the UI (${#ui_files} view/theme files, $api_lines interaction lines)."
f="$dir/$version"
if [[ ! -f $f ]]; then
  print -u2 "REFUSED: $version changes how the app looks or responds, and nobody signed off a hand test of this DMG."
  print -u2 "Install the DMG, click through every changed surface like a user, then record the sign-off:"
  print -u2 "  mkdir -p $dir && echo '$dmg_sha <who> <when> <what was tested>' > $f"
  exit 3
fi
signed=$(awk 'NR==1{print $1}' "$f")
if [[ $signed != $dmg_sha ]]; then
  print -u2 "REFUSED: the sign-off in $f is for DMG $signed, not this DMG $dmg_sha. Rebuilt after the test? Test again."
  exit 3
fi
print "check-ui-signoff: hand-tested and signed off: $(cut -c1-200 "$f" | head -1)"
