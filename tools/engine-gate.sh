#!/bin/bash
# The gate for a match finder or parser change: the working tree's LZ engines against
# a base commit's, on one thread, engine only (tools/enginebench/enginebench.ail).
#   tools/engine-gate.sh [--same] [BASE]     from the repository root; BASE defaults to origin/main
#   --same     the change is speed-only: every packed byte must equal the base's
#   AIL=/path/to/ail (default ../ail)   MB=8 corpus cap   RUNS=1 (times are the fastest of RUNS)
#   MODES="fast lz opt"   BLOCK_KB= (default: 1024 for fast, 4096 for lz and opt)
#   CORPUS=DIR keeps the corpora between runs (built there when the directory is empty)
# Corpora are the six of tools/bench-matrix.sh. Prints one Markdown table and ends with
# `ENGINE GATE GREEN` or `ENGINE GATE RED (N)`. RED when a block fails its round trip,
# when a compressible corpus packs bigger than the base, or, with --same, when any sum
# differs. `random` and `gzipped` are timed but not sized: the archive stores such blocks.
set -u
same=0
[ "${1:-}" = --same ] && { same=1; shift; }
base=${1:-origin/main}
cd "$(git rev-parse --show-toplevel)"
ail_dir=$(cd "${AIL:-../ail}" && pwd)
cap=$(( ${MB:-8} * 1048576 ))
runs=${RUNS:-1}
tmp=$(mktemp -d)
trap 'git worktree remove --force "$tmp/base" >/dev/null 2>&1; rm -rf "$tmp"' EXIT
git worktree add --detach "$tmp/base" "$base" >/dev/null 2>&1 || { echo "ENGINE GATE RED (no commit $base)"; exit 1; }
# The driver needs the engine modules beside it (a module is a directory under the package root).
# They are copied, not linked: the build cache misses an edit to a module behind a symlink.
build() { # tree out
  local p="$tmp/pkg-$2"
  mkdir -p "$p"
  for m in lz fast crc; do cp -R "$1/$m" "$p/$m"; done
  cp "$1/tools/enginebench/enginebench.ail" "$p/"  # each tree its own driver: a new mode is not in the base
  (cd "$p" && "$ail_dir/ail" build --no-cache enginebench.ail -o "$tmp/$2" >"$tmp/$2.log" 2>&1) || { cat "$tmp/$2.log"; echo "ENGINE GATE RED (build $2)"; exit 1; }
}
build "$tmp/base" eb-base
build "$PWD" eb-new
c=${CORPUS:-$tmp/corpus}
mkdir -p "$c"
if [ ! -s "$c/source" ]; then
  find "$ail_dir/compiler" -name '*.ail' -print0 | sort -z | xargs -0 cat | head -c "$cap" >"$c/source"
  cat "$ail_dir"/docs/*.md "$ail_dir"/docs/*/*.md | head -c "$cap" >"$c/prose"
  awk -v n="$cap" 'BEGIN{srand(1); while (s < n) { l = sprintf("2026-10-25T12:%02d:%02d level=%s req=%d path=/api/v1/items/%d ms=%d\n", int(rand()*60), int(rand()*60), (rand()<.9?"info":"warn"), int(rand()*1e6), int(rand()*500), int(rand()*900)); printf "%s", l; s += length(l) } }' >"$c/logs"
  head -c "$cap" /dev/urandom >"$c/random"
  tar -C "$ail_dir" -cf - docs compiler 2>/dev/null | gzip -6 | head -c "$cap" >"$c/gzipped"
  for b in "$ail_dir"/.native/* /usr/bin/*; do [ -f "$b" ] && head -c 4 "$b" | grep -q $'\x7fELF\|\xcf\xfa\xed\xfe' && cat "$b"; done 2>/dev/null | head -c "$cap" >"$c/exe"
fi
fails=0
echo "| corpus | mode | base bytes | new bytes | change | base ms | new ms | speed | bytes |"
echo "|---|---|---:|---:|---:|---:|---:|---:|---|"
for f in "$c"/*; do
  name=$(basename "$f")
  for m in ${MODES:-fast lz opt}; do
    kb=${BLOCK_KB:-$([ "$m" = fast ] && echo 1024 || echo 4096)}
    # shellcheck disable=SC2046
    set -- $("$tmp/eb-base" "$m" "$f" "$kb" "$runs") $("$tmp/eb-new" "$m" "$f" "$kb" "$runs")
    # MODE N bytes c MS ms d MS ms sum S, twice
    if [ $# -ne 22 ]; then echo "| $name | $m | ROUND TRIP FAILED: $* |"; fails=$((fails+1)); continue; fi
    bb=$2; bms=$5; bsum=${11}; nb=${13}; nms=${16}; nsum=${22}
    note=same
    if [ "$bsum" != "$nsum" ]; then
      note=differ
      [ $same = 1 ] && { note="DIFFER (--same)"; fails=$((fails+1)); }
    fi
    if [ "$nb" -gt "$bb" ] && [ "$name" != random ] && [ "$name" != gzipped ]; then note="$note, BIGGER"; fails=$((fails+1)); fi
    printf '| %s | %s | %d | %d | %+.3f%% | %d | %d | %.2fx | %s |\n' "$name" "$m" "$bb" "$nb" \
      "$(echo "($nb - $bb) * 100 / $bb" | bc -l)" "$bms" "$nms" "$(echo "$bms / ($nms + 0.001)" | bc -l)" "$note"
  done
done
[ $fails = 0 ] && echo "ENGINE GATE GREEN" || echo "ENGINE GATE RED ($fails)"
[ $fails = 0 ]
