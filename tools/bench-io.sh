#!/bin/bash
# Clove's container and I/O path: time and peak memory of each command on many small files,
# many tiny files and one big text file, for two builds, with a byte-identity check of the archives.
#   bench-io.sh BASE_CLOVE NEW_CLOVE [AIL_DIR]     two built clove binaries; AIL_DIR (default ../ail) is the corpus source
# Prints one Markdown table. The last line is `IDENTICAL` or `DIFFERENT (N)`: whether NEW wrote
# the same archive bytes as BASE and extracted the same trees. HEAVY=1 adds the slow common-word grep.
set -eu
base=$(realpath "$1"); new=$(realpath "$2"); ail_dir=$(realpath "${3:-../ail}")
tmp=$(mktemp -d "${TMPDIR:-/tmp}/clove-io.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir small && git -C "$ail_dir" archive HEAD | tar -x -C small
mkdir tiny && for d in $(seq 0 99); do mkdir tiny/d$d; for i in $(seq 0 199); do
  echo "{\"id\": $((d*200+i)), \"name\": \"item-$i\", \"dir\": $d, \"tags\": [\"a\",\"b\"]}" >tiny/d$d/f$i.json; done; done
find small -type f -name "*.ail" -o -type f -name "*.md" | sort | xargs cat >big.txt; cat big.txt big.txt >>big.txt.2; mv big.txt.2 big.txt
cat >tm.py <<'PY'
import sys, time, resource, subprocess
t = time.time(); p = subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
e = time.time() - t; r = resource.getrusage(resource.RUSAGE_CHILDREN)
print("%d ms | %.2f | %.2f | %d%s" % (e * 1000, r.ru_utime, r.ru_stime, r.ru_maxrss // 1024, "" if p.returncode == 0 else " FAILED"))
PY
row() { printf '| %s | %s | %s | %s |\n' "$c" "$1" "$who" "$(python3 tm.py "${@:2}")"; }
diffs=0
echo "| corpus | command | build | wall | user s | sys s | peak MB |"
echo "|---|---|---|---:|---:|---:|---:|"
for c in small tiny big.txt; do
  case $c in small) one=small/AGENTS.md;; tiny) one=tiny/d0/f0.json;; *) one=big.txt;; esac
  for who in base new; do
    [ $who = base ] && b=$base || b=$new
    a=$who-$c.clove
    row "a -m fast" "$b" a -m fast "$a" "$c"
    printf '| %s | archive bytes | %s | %s | | | |\n' "$c" "$who" "$(wc -c <"$a")"
    row "l" "$b" l "$a"
    row "l --json" "$b" l --json "$a"
    row "describe --json" "$b" describe --json "$a"
    row "t" "$b" t "$a"
    row "x" "$b" x "$a" "x-$who-$c"
    row "read (one file)" "$b" read "$a" "$one" --out /dev/null
    row "grep rare" "$b" grep --json --max 100000000 "$a" "zzqqxxnomatch"
    row "grep 'fn main'" "$b" grep --json --max 100000000 "$a" "fn main"
    [ "${HEAVY:-0}" = 1 ] && row "grep 'the'" "$b" grep --json --max 100000000 "$a" "the"
    "$b" grep --json --max 100000000 "$a" "fn main" >"grep-$who-$c.json" 2>/dev/null || true
  done
  cmp -s "base-$c.clove" "new-$c.clove" || { echo "DIFFERENT archive: $c"; diffs=$((diffs+1)); }
  diff -rq "x-base-$c" "x-new-$c" >/dev/null || { echo "DIFFERENT extract: $c"; diffs=$((diffs+1)); }
  diff -rq "$c" "x-new-$c/$c" >/dev/null || { echo "DIFFERENT from the source: $c"; diffs=$((diffs+1)); }
  # "decoded" counts distinct blocks since the block-major grep, so it is masked
  sed -e "s/base-$c/A/" -e 's/"decoded": [0-9]*/"decoded": N/' "grep-base-$c.json" >g1
  sed -e "s/new-$c/A/" -e 's/"decoded": [0-9]*/"decoded": N/' "grep-new-$c.json" >g2
  cmp -s g1 g2 || { echo "DIFFERENT grep output: $c"; diffs=$((diffs+1)); }
done
for m in lz max; do
  "$base" a -m $m b-$m.clove tiny >/dev/null; "$new" a -m $m n-$m.clove tiny >/dev/null
  cmp -s b-$m.clove n-$m.clove || { echo "DIFFERENT archive: tiny -m $m"; diffs=$((diffs+1)); }
done
[ $diffs = 0 ] && echo IDENTICAL || echo "DIFFERENT ($diffs)"
