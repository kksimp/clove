#!/bin/bash
# Ratio against speed: clove's modes and block sizes beside 7z, xz and zstd at several levels,
# one row per (corpus file, tool setting), so a change can be judged on the whole curve.
#   tools/bench-pareto.sh CORPUS_DIR [CLOVE_BINARY]    from the repository root
# CORPUS_DIR is what tools/corpus-linux.sh wrote. Without CLOVE_BINARY the tree is built
# (AIL=/path/to/ail, default ../ail). CLOVE="set1 set2" and REFS="..." choose the settings;
# REFS=none skips the other tools. ONLY="exe dict" keeps to some corpus files.
# Prints tab-separated: corpus tool bytes ratio wall_c cpu_c wall_d cpu_d peak_mb (seconds; cpu is user+sys).
# A failed round trip prints FAIL in the bytes column.
set -eu
dir=$(cd "${1:?usage: tools/bench-pareto.sh CORPUS_DIR [CLOVE_BINARY]}" && pwd)
cd "$(git rev-parse --show-toplevel)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -n "${2:-}" ]; then clove=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
else "${AIL:-../ail}/ail" build clove.ail -o "$tmp/clove" >/dev/null; clove="$tmp/clove"; fi
# A clove setting is the arguments of `a` with spaces as commas.
CLOVE=${CLOVE:-"-m,fast -m,lz -m,opt -m,opt,-b,4096 -m,opt,-b,65536 -m,max -m,max,-b,65536"}
REFS=${REFS:-"7z-mx1 7z-mx3 7z-mx5 7z-mx7 7z-mx9 xz-6 xz-9e zstd-3 zstd-9 zstd-19 zstd-22"}
tm() { # log, command: wall, cpu and peak RSS of the command into log
  local log=$1; shift
  /usr/bin/time -f '%e %U %S %M' -o "$log" "$@" >/dev/null 2>&1
}
fld() { awk -v k="$2" 'END{ if (k == "w") print $1; else if (k == "c") print $2 + $3; else print int($4 / 1024) }' "$1"; }
row() { # corpus tool bytes
  local peak
  peak=$(fld "$tmp/t1" m); [ "$(fld "$tmp/t2" m)" -gt "$peak" ] && peak=$(fld "$tmp/t2" m)
  printf '%s\t%s\t%s\t%.3f\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$(echo "$size / $3" | bc -l 2>/dev/null || echo 0)" \
    "$(fld "$tmp/t1" w)" "$(fld "$tmp/t1" c)" "$(fld "$tmp/t2" w)" "$(fld "$tmp/t2" c)" "$peak"
}
printf 'corpus\ttool\tbytes\tratio\twall_c\tcpu_c\twall_d\tcpu_d\tpeak_mb\n'
for f in "$dir"/*; do
  name=$(basename "$f"); [ "$name" = MANIFEST ] && continue
  if [ -n "${ONLY:-}" ]; then case " $ONLY " in *" $name "*) ;; *) continue ;; esac; fi
  size=$(wc -c <"$f")
  for set in $CLOVE; do
    rm -rf "$tmp/a.clove" "$tmp/x"
    # shellcheck disable=SC2086
    tm "$tmp/t1" "$clove" a ${set//,/ } "$tmp/a.clove" "$f" || true
    tm "$tmp/t2" "$clove" x "$tmp/a.clove" "$tmp/x" || true
    bytes=FAIL; cmp -s "$f" "$tmp/x/${f#/}" && bytes=$(wc -c <"$tmp/a.clove")
    label=${set//,/}; label=${label//-m/}
    [ "$bytes" = FAIL ] && { printf '%s\tclove-%s\tFAIL\n' "$name" "$label"; continue; }
    row "$name" "clove-$label" "$bytes"
  done
  [ "$REFS" = none ] && continue
  for ref in $REFS; do
    cmd=${ref%%-*}; lvl=${ref#*-}
    command -v "$cmd" >/dev/null || continue
    rm -rf "$tmp/o" "$tmp/o.7z" "$tmp/d"
    case $cmd in
      7z) tm "$tmp/t1" 7z a -bd -y "-$lvl" "$tmp/o.7z" "$f"; tm "$tmp/t2" 7z x -bd -y "-o$tmp/d" "$tmp/o.7z"; o="$tmp/o.7z" ;;
      xz) tm "$tmp/t1" sh -c "xz -$lvl -T0 -c '$f' >$tmp/o"; tm "$tmp/t2" xz -dc "$tmp/o"; o="$tmp/o" ;;
      zstd) u=; [ "$lvl" -gt 19 ] && u=--ultra
        tm "$tmp/t1" sh -c "zstd $u -$lvl -T0 -q -c '$f' >$tmp/o"; tm "$tmp/t2" zstd -dc "$tmp/o"; o="$tmp/o" ;;
    esac
    row "$name" "$ref" "$(wc -c <"$o")"
  done
done
