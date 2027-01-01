#!/bin/bash
# Clove's gate: ail check, fmt --check and the tests, with the AIL checkout pinned in .ail-version.
#   tools/check.sh            from the repository root; AIL=/path/to/ail (default ../ail)
# Prints only failures; the last line is `CHECK GREEN` or `CHECK RED (N)`.
set -u
cd "$(git rev-parse --show-toplevel)"
ail_dir=${AIL:-../ail}
pin=$(cat .ail-version)
have=$(git -C "$ail_dir" rev-parse --short=8 HEAD 2>/dev/null || echo none)
[ "$have" = "${pin:0:8}" ] || echo "note: $ail_dir is at $have, .ail-version pins $pin"
ail="$ail_dir/ail"
fails=0
export AIL_FIX=0  # the gate only reads: no automatic source fixes (AIL v0.3.0 and later)
red() { fails=$((fails+1)); echo "RED $1"; }
files=$(git ls-files '*.ail')
# shellcheck disable=SC2086
"$ail" fmt --check $files >/dev/null 2>&1 || red "fmt: run $ail fmt on the files above"
"$ail" check --no-tests . >/dev/null 2>&1 || red "$ail check --no-tests ."  # the tests run below
# `ail test FILE` loads one file, so a module split over several files (fast/) is tested through a
# root file that uses it (fast_test.ail runs the module's own tests too). A skipped test is a failure.
for f in $(grep -l '^@test' $files); do
  d=$(dirname "$f")
  [ "$d" != . ] && [ "$(git ls-files "$d/*.ail" | wc -l)" -gt 1 ] && continue
  out=$("$ail" test "$f" 2>&1) || red "$ail test $f"
  case "$(echo "$out" | tail -1)" in *skipped*) red "$ail test $f: skipped tests" ;; esac
done
for f in $(git ls-files '*.sh'); do bash -n "$f" || red "bash -n $f"; done
# grep, describe, read and serve against grep(1) and the files (about 10 s with the build)
AIL="$ail_dir" bash tools/smoke-search.sh >/dev/null 2>&1 || red "tools/smoke-search.sh (run it to see the failures)"
[ $fails = 0 ] && echo "CHECK GREEN" || echo "CHECK RED ($fails)"
[ $fails = 0 ]
