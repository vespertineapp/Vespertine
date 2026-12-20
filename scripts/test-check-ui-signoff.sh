#!/bin/zsh
# Tests scripts/check-ui-signoff.sh against the real 1.4.5 release, whose sidebar change (#594 -> #602) shipped untested by hand.
set -uo pipefail
cd "$(dirname $0)/.."
t=$(mktemp -d); trap 'rm -rf $t' EXIT
b=$(git rev-list -n1 v1.4.5) || { print "needs the v1.4.5 tag (git fetch --tags)"; exit 1; }
fail=0
check() { local want=$1; shift; VESPERTINE_SIGNOFF_DIR=$t scripts/check-ui-signoff.sh "$@" >/dev/null 2>&1; local rc=$?
  if [[ $rc == $want ]]; then print "ok   $desc"; else print "FAIL $desc (exit $rc, wanted $want)"; fail=1; fi; }
desc="1.4.5 without a sign-off is refused";        check 3 1.4.5 $b sha-a
print "sha-b Alex" > $t/1.4.5
desc="a sign-off for a different DMG is refused";  check 3 1.4.5 $b sha-a
print "sha-a Alex 2026-12-19 sidebar clicks" > $t/1.4.5
desc="a sign-off for this exact DMG passes";        check 0 1.4.5 $b sha-a
exit $fail
