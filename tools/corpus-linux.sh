#!/bin/bash
# Builds the Linux bench corpus: real data of many kinds from Ubuntu packages, with no
# network beyond the apt mirror (the cloud containers cannot reach the Silesia or enwik hosts).
#   tools/corpus-linux.sh DIR [MAX_MB]     from the repository root; AIL=/path/to/ail (default ../ail)
# Writes one file per kind into DIR (each capped at MAX_MB, default 16) and DIR/MANIFEST
# (name, bytes, sha256), so two containers can check they bench the same bytes.
# Needs apt-get (download only; nothing is installed besides python3-pil for the image).
set -eu
out=${1:?usage: tools/corpus-linux.sh DIR [MAX_MB]}
cap=$(( ${2:-16} * 1048576 ))
cd "$(git rev-parse --show-toplevel)"
ail_dir=$(cd "${AIL:-../ail}" && pwd)
mkdir -p "$out"
out=$(cd "$out" && pwd)
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
export LC_ALL=C
pkg() { # name: download and unpack into $w/NAME
  mkdir -p "$w/$1" "$w/deb"
  (cd "$w/deb" && apt-get download "$1" >/dev/null 2>&1) || { echo "skip: cannot download $1" >&2; return 1; }
  dpkg -x "$w"/deb/"$1"_*.deb "$w/$1"
}
keep() { head -c "$cap" >"$out/$1"; }
files() { find "$@" -type f -print0 | sort -z; }

# AIL source and Markdown prose
files "$ail_dir/compiler" -name '*.ail' | xargs -0 cat 2>/dev/null | keep source
cat "$ail_dir"/docs/*.md "$ail_dir"/docs/*/*.md | keep prose
# C headers as a tar: many small files of code
pkg linux-libc-dev && tar -C "$w/linux-libc-dev" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - usr | keep ctar
# A dictionary (Webster 1913): long English text with markup
pkg dict-gcide && gzip -dc "$w"/dict-gcide/usr/share/dictd/gcide.dict.dz | keep dict
# XML (CLDR locale data)
pkg unicode-cldr-core && files "$w/unicode-cldr-core" -name '*.xml' | xargs -0 cat 2>/dev/null | keep xml
# Text tables (the Unicode character database)
pkg unicode-data && files "$w/unicode-data" -name '*.txt' | xargs -0 cat 2>/dev/null | keep table
# A package database: records of key: value lines
for f in /var/lib/apt/lists/*_Packages*; do /usr/lib/apt/apt-helper cat-file "$f"; done 2>/dev/null | keep pkgdb
# Machine code: programs and shared libraries (x86-64 ELF)
for b in /usr/bin/*; do [ -f "$b" ] && [ ! -L "$b" ] && head -c 4 "$b" | grep -q $'\x7fELF' && cat "$b"; done 2>/dev/null | keep exe
files /usr/lib/x86_64-linux-gnu -maxdepth 1 -name '*.so*' | xargs -0 cat 2>/dev/null | keep lib
# Fonts: structured binary tables
pkg fonts-dejavu-core && files "$w/fonts-dejavu-core" -name '*.ttf' | xargs -0 cat 2>/dev/null | keep font
# A photograph as raw RGB, and PCM audio
if pkg ubuntu-wallpapers-noble; then
  python3 -c 'import PIL' 2>/dev/null || apt-get install -y python3-pil >/dev/null 2>&1 || true
  files "$w/ubuntu-wallpapers-noble" \( -name '*.jpg' -o -name '*.png' \) | head -z -n 4 | xargs -0 python3 -I -c '
import sys
from PIL import Image
for p in sys.argv[1:]:
    im = Image.open(p).convert("RGB")
    sys.stdout.buffer.write(b"P6\n%d %d\n255\n" % im.size + im.tobytes())
' 2>/dev/null | keep image
fi
# Already-compressed media as shipped: the wallpaper JPEG and PNG files, joined, not decoded
[ -d "$w/ubuntu-wallpapers-noble" ] && files "$w/ubuntu-wallpapers-noble" \( -name '*.jpg' -o -name '*.png' \) | xargs -0 cat 2>/dev/null | keep media
pkg alsa-utils && files "$w/alsa-utils" -name '*.wav' | xargs -0 cat 2>/dev/null | keep audio
# Synthetic: logs, random, and already compressed
awk -v n="$cap" 'BEGIN{srand(1); while (s < n) { l = sprintf("2026-10-25T12:%02d:%02d level=%s req=%d path=/api/v1/items/%d ms=%d\n", int(rand()*60), int(rand()*60), (rand()<.9?"info":"warn"), int(rand()*1e6), int(rand()*500), int(rand()*900)); printf "%s", l; s += length(l) } }' | keep logs
python3 -I -c 'import random,sys; random.seed(1); sys.stdout.buffer.write(random.randbytes(int(sys.argv[1])))' "$cap" | keep random
gzip -6 -n -c "$out/dict" | keep gzipped
# Package files as downloaded (compressed members inside an ar archive)
files "$w/deb" -name '*.deb' | xargs -0 cat 2>/dev/null | keep debs
# One stream with blocks of every kind: 1.5 MB pieces of prose, media, source and
# machine code in turn, as a tar
mkdir -p "$w/mixed"
for r in 0 1 2; do
  for k in prose media source exe; do
    [ -f "$out/$k" ] && tail -c +$(( r * 1572864 + 1 )) "$out/$k" | head -c 1572864 >"$w/mixed/$r-$k"
  done
done
tar -C "$w/mixed" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - . | keep mixed
for f in "$out"/*; do [ -s "$f" ] || rm -f "$f"; done
(cd "$out" && rm -f MANIFEST && for f in *; do printf '%s %d %s\n' "$f" "$(wc -c <"$f")" "$(sha256sum <"$f" | cut -d' ' -f1)"; done >"$w/m" && mv "$w/m" MANIFEST)
cat "$out/MANIFEST"
