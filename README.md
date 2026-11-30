# clove: an archiver with its own compressor, written entirely in AIL

Clove is a command-line archiver (add, extract, list, test) built on a new
compression algorithm: a bitwise context-mixing model with a long-range match
model, written only in AIL with integer arithmetic, so every machine produces the
same bytes. It is the larger program for comparing AIL with C and with 7-Zip.

```sh
./ail run clove.ail a out.clove src/ notes.txt    # add (block size with -b KB)
./ail run clove.ail l --json out.clove            # list (--json for agents)
./ail run clove.ail t out.clove                   # test: decode every block, check CRCs
./ail run clove.ail x out.clove dir               # extract
./ail run clove.ail a --json out.clove src/       # a, c, x, d, t: one JSON summary, or -q for nothing
./ail run clove.ail read out.clove a.txt --range 0:4096   # part of one file, decoding only its blocks
./ail run clove.ail grep out.clove "TODO" -i      # lines holding the text; the trigram index skips blocks that cannot match
./ail run clove.ail describe --json out.clove     # kinds, line counts, codecs, index size, without decoding
./ail run clove.ail serve                         # MCP server on stdio: clove_list, clove_describe, clove_read, clove_grep
./ail run clove.ail bench corpus.txt              # ratio, speed, round-trip check
bench.sh corpus.txt                               # native build vs gzip/xz/zstd/7z
```

`a`, `c`, `x`, `d` and `t` print a line per file and a total by default. With `--json` they print
one object instead, `{"ok": true, "archive": ..., "entries": N, "bytes_in": N, "bytes_out": N,
"blocks": N, "ms": N}` (`bytes_in` is what the command read: the files for `a`, the archive for `x`
and `t`; `bytes_out` what it wrote or checked), and with `-q` nothing on success (`-q` wins over
`--json`). Errors go to standard error either way, with a non-zero exit.

Blocks compress and decode on every core. `-t N` with any command caps the
threads at N (1 to 64; `AIL_THREADS=N` does the same); the archive's bytes do not
depend on it.

## Levels

`-1` to `-9` pick an engine, a block size and the engine's own level (`ladder` in clove.ail);
`-b` still overrides the block. On the 15-file Linux bench corpus (`tools/corpus-linux.sh`,
191 MB, 22 MB of it incompressible), 4 cores, main fc730de, 2026-11-30, each level is smaller
than the one below it:

| level | engine, block, engine level | bytes | CPU s | wall s | decode CPU s |
|---|---|---:|---:|---:|---:|
| -1 | fast, 1 MB, parse 1 | 65,233,295 | 5.0 | 3.9 | 1.7 |
| -2 | fast, 1 MB, parse 2 | 61,637,695 | 6.2 | 2.5 | 1.8 |
| -3 | fast, 1 MB, parse 3 (`-m fast`, the default) | 59,796,097 | 9.6 | 3.7 | 1.7 |
| -4 | lz, 4 MB, level 4 | 55,468,148 | 20.9 | 8.9 | 4.6 |
| -5 | opt, 4 MB, depth 4 | 53,223,424 | 55.1 | 20.4 | 3.9 |
| -6 | opt, 4 MB, depth 32 (`-m opt`) | 51,352,318 | 91.3 | 31.1 | 3.9 |
| -7 | opt, 16 MB, depth 32 | 50,530,305 | 108.9 | 109.4 | 3.5 |
| -8 | max, 4 MB (`-m max`) | 46,074,505 | 257.9 | 90.4 | 270.0 |
| -9 | max, 16 MB | 45,624,184 | 251.6 | 253.5 | 260.8 |

Settings measured and left off the ladder: `-m lz` (level 5, 1 MB: 56,370,282 bytes, 20.7
CPU s), lz level 2 at 1 MB (57,757,329, 12.7), lz level 6 at 4 MB (54,900,241, 33.2), opt
depth 8 and 16 at 4 MB (52,415,940, 66.7 and 51,683,697, 81.1).

-7 and -9 cost about the CPU of the level below them, but on inputs under 64 MB they use
fewer cores (one 16 MB block per core), so their wall time is about three times longer here.
On one 84 MB input (dict, xml, pkgdb, table and logs joined; main 221e33b) -7 was 2.9% smaller
than `-m opt` (11,933,705 against 12,293,099 bytes) at 33 s against 15 s wall, where 7z -mx9
is 11,723,191 bytes in 31 s.

## Archive format (`CLV7`)

Fixed-width integers are little-endian; `varint` is unsigned LEB128 (at most 8 bytes).
The whole index is at the front, so one read finds any block of any file. The entries'
bytes follow each other in index order as one stream (solid, as 7-Zip: directories first,
then files sorted by extension and name, so files alike share blocks and a small file
starts with a warm model); the stream is cut into independent blocks.

```
head:  "CLV7" | varint entry count | varint block size in KB | varint stream length
       | varint index length * 4 + index codec (0 stored, 2 lz, 3 fast)
       | varint packed index length (only when the codec is not 0) | u32 CRC32 of the index
       (the block count is the stream length divided by the block size, rounded up)
index: packed with the codec; unpacked, one column after another:
       per entry: varint bytes shared with the previous entry's name
       per entry: varint length of the rest of the name
       the rest of every name, joined (names are UTF-8, relative, no "..", at most 64 KB)
       per entry: u8 kind (0 file, 1 directory, 2 link, 3 duplicate file; plus 4 when the
                  file's bytes hold a NUL byte, on kinds 0 and 3 only)
       per duplicate: varint how many entries back its file is (an earlier kind 0 entry
                      with bytes of its own; the duplicate adds nothing to the stream)
       per entry: varint size (0 for a duplicate: its file's);  per entry: varint mode
       per entry: varint modified ms minus the previous entry's (zigzag: 2d, or -2d-1 when negative)
       per entry: varint newlines before the entry in its first block;  per entry: varint newlines in it
                  (both 0 for a duplicate: its file's)
       per block: varint packed length;  per block: u32 CRC32 of the raw block
       per block: u8 engine: low 4 bits codec (0 stored, 1 cm, 2 lz, 3 fast), next 2 bits filter
                  (0 none; 3 the payload starts with the per-segment filter list below;
                  1 x86-64 and 2 ARM64 whole-block filters are read but no longer written),
                  bit 6 reserved for primed blocks (the block continues the previous block's group),
                  bit 7 the block holds a NUL byte (stored blocks too)
data:  the packed blocks, in order; a block's offset is the sum of the packed lengths before it
filter list (filter 3): one segment covering the block is its code byte alone; otherwise a 0
       byte, a varint segment count, and per segment a varint length and the code byte (codes:
       0 none, 3 + 16 * stride delta, 4 x86-64 calls and RIP-relative operands, 5 ARM64 bl and
       ADRP); the lengths sum to the block's raw length; the coded bytes follow
```

Filters run before the codec and are undone after it, per segment: a block is cut into 64 KB
segments, each gets a filter from an 8 KB window in its middle, and neighbours with the same filter
merge, so a block holding source then audio filters only the audio. The executable filters turn
relative call targets (and x86-64 RIP-relative operands of mov, lea and cmp, and ARM64 ADRP pages)
into absolute positions in the block; a segment gets one when calls in it repeat a target, so data
sections inside programs stay unfiltered and code inside tars is filtered (max keeps the file
header's filter where there is one). The delta filter stores each byte as its difference from the
byte `stride` back, for pixels and audio samples; the stride (1, 2, 3, 4, 6 or 8) comes from the
order-0 entropy of the window, and a run grows into neighbouring segments it does not hurt. Fast
keeps a delta run from counts alone, coding nothing extra: its sample must repeat more four-byte
strings after delta (by 2% of positions, or by any amount when delta also cuts the order-0
entropy under 85%). The opt engine keeps a delta run when a quick trial on its sample (lz level 1)
codes at least 2% smaller, and, when it sits beside other data, when the whole block codes 2%
smaller with it under the fast engine; max drops runs whose sample repeats much and codes the
block both ways.

CLV7 (from CLV6): whole-file dedup, a smaller head, no trailer on archives of one block or
none, engine bit 7, and fast blocks of version 4. At `a`, files that share a size with another
file are keyed by a hash of their first block and compared byte for byte (never by hash alone);
a file equal to an earlier one becomes a duplicate entry. `x` copies it from its file, and `l`,
`read`, `grep` and `describe` treat it as a whole file (`l` shows packed 0). Each file also
records whether its own bytes hold a NUL byte (`describe --json` shows it as `nul`), so a text
file is known as text even when it shares a block with a binary one. A block shorter than
64 KB (a small input, or a stream's last block) is packed with fast and opt, and with cm too
when it is the whole input, and keeps the smallest. The archive of an empty file is about 27
bytes plus its name.

Columns put alike values together, so the index packs well: 20,000 tiny JSON files make an index
of 0.97 MB in CLV5 and 22 KB in CLV6. The index is packed with the fast engine, or with lz when
that is at least a third smaller (fast decodes about four times faster, and `l`, `read` and `grep`
all decode the index); stored when neither shrinks it. A packed index may expand at most 256 times,
which bounds what a damaged length can make a reader allocate; every field is range-checked and the
CRC covers the whole index, so a damaged archive gives `clove.format`, never a trap.

Blocks (default 1 MB for fast and lz, 4 MB for opt and max) are independent, so `a`, `x`, `t` and `read` work one block per
core with `par for`, reading only the bytes they need, and `read FILE --range A:B` decodes only the blocks it needs.
A block of bytes that look incompressible (random, already compressed) is stored without going
through an engine (`probe/probe.ail`). In max mode a block cm would code barely smaller
than fast is coded with fast, which costs a twentieth of cm's time to compress and a hundredth
to decode (`pick/pick.ail`): a sample of eight 16 KB slices is coded with both engines, and
when cm's gain on it is under `--trade PCT` percent (default 3) the block goes to fast; from
10% cm runs alone; in between both run and the smaller is kept. `--trade 0` never skips cm, so
the archive is never bigger than plain max. The engine byte records the codec per block, so
the reader needs nothing new. A symbolic link is stored as
kind 2 with its target as its bytes. `x` writes every file first, then makes the links (so no
file is ever written through one; a link that cannot be made is reported and skipped), then
restores modes (the rwx bits only; set-id and sticky bits are dropped, as tar does for a user
who is not root) and modified times, directories last.

## Trigram trailer (`CLX2`, `search/search.ail`)

Optional, after the last block; readers that do not know it ignore it, and `grep` falls back
to scanning every block when it is missing. An archive of one block or none has no trailer: its
one block is always a candidate, its newline count is the sum of the entries' newlines, and its
text flag is engine bit 7.

```
per block: u32 newline count | u8 text flag (no NUL byte) | u8 k (0, or 6..15) | 2^k bits Bloom filter
then:      u32 trailer length (this word and the magic included) | "CLX2"
```

A binary block (one holding a NUL byte) has k 0 and no filter bytes: its trigrams would fill any
filter, so it would cost 4 KB and rule nothing out, and it is a candidate for every text: the text
files that share it are still searched. An archive whose
stream is at most 256 KB has k 0 on every block: `grep` decodes each block at most once and
decoding so little takes about a millisecond, so the filter would only cost bytes (a 10 KB text
file's archive is about 1 KB smaller).

A trigram is folded to ASCII lower case, hashed to 15 bits, and set in the block's filter, which is
folded in half while under 30% full. A block's filter also holds the trigrams that start in its
last two bytes. A candidate block is one whose filter holds every trigram of the text, or a run of
its first trigrams while the successor's filter (or a successor with no filter) holds the rest, the
split a match that crosses the boundary makes. The successor of a candidate is decoded only when it
is a candidate itself, when the candidate's last bytes start the text, or when the candidate's last
hit's line runs on into it, so matches and lines that cross a boundary are found. `grep` treats the text as a literal (at most one block long), reports
the first match per line with file, line, the match's byte offset and the text around it (at most 512 bytes), skips files whose bytes hold a NUL
byte unless `-a`, and stops at `--max` lines (default 200). Line numbers come from the newline counts,
so no earlier block is decoded.

### Search semantics

- **Literal bytes.** The text is matched byte for byte, so UTF-8 works as typed (`café` finds `café`);
  there is no regex, no Unicode normalisation and no word matching. At most one block long.
- **`-i` folds ASCII only** (`A-Z` to `a-z`), in the filter and in the match. `É` does not match `é`.
- **Under three bytes** no trigram exists, so every text block is a candidate and is scanned.
- **Binary data.** A file whose bytes hold a NUL byte (the index's per-file flag) is skipped unless
  `-a`; `--json` reports the number of such files as `skipped_binary`. A text file that shares a block
  with a binary one is searched. Text in UTF-16 or other NUL-bearing encodings needs `-a`.
  `describe` reports `content` per file the same way: `binary` (a NUL byte), `text`, or `unknown` (empty).
- **Lines.** A line ends at `\n` or at the end of its file. One hit per line; `line` counts from 1 and comes from the newline counts,
  `offset` is the match's byte offset in the file. Lines longer than a block are cut at the block
  and its successor, and the text shown is at most 512 bytes around the match.
- **Report.** `--json` gives `blocks` (the blocks of the files searched, a block shared by several
  files counted once per file), `decoded` (distinct blocks decoded: each block is decoded and scanned
  once however many files share it, in batches read ahead, so a `--max` stop may count a few more
  than it used) and `indexed`; `tools/bench-grep.sh`
  turns them into a table against extract + grep, with the index size.

`serve` speaks MCP (JSON-RPC, one message per line) with tools `clove_list`, `clove_describe`,
`clove_read` and `clove_grep`; tool errors carry the same `clove.usage` and `clove.format` rules.
It keeps the last archive's parsed index and trailer, and reads them again only when the path, size
or modified time changes; it also keeps the blocks the last `clove_read` decoded (reading the files of
one block decodes it once) and the last `clove_list` or `clove_describe` text. The server is read-only:
it has no add or extract tool.

## In-place extraction (`x --in-place`)

A zip or 7z archive must stay whole until the last file is out, so extracting needs the archive
plus the whole output on disk. Clove's index is at the front and every block is independent, so
`x --in-place ARCHIVE [DIR]` decodes from the last block backwards, a batch at a time: each block's
bytes go into their files at their own offsets (a file first touched by its tail grows with zeros,
sparse where the file system allows), the files the batch wrote are synced, and only then is the
archive cut to the start of the batch's lowest block. The search trailer goes with the first cut;
the archive is removed at the end. The spare space needed beyond the output is one batch of raw
blocks (two per thread, 4 to 64; 8 MB for a fast archive at 4 threads), printed when it finishes.
Extracting 60 MB of random data and 35 MB of text from a 68 MB archive peaked at 105 MB on disk in
place, against 165 MB for `x` and a kept archive.

Interruption is safe: a stopped run leaves an archive that ends exactly at a block's start, and
`x --in-place` on it finishes the job with the blocks still whole (a batch written but not yet cut
is written again with the same bytes). Link targets are kept in `ARCHIVE.clove-links` until the
links are made at the end. The tree is the one `x` gives: the same bytes, links, modes and times.
A partly consumed archive can only be finished this way: `t`, `x`, `read` and `grep` stop with
`clove.format` and say so.

The cost is one sync per file written (a file system has to put the bytes down before the archive
gives up its copy): on the Linux cloud container `x --in-place` of 20,000 tiny files takes about
5.5 s against 1.6 s for `x`; on one large file the two are within a quarter.

## Error rules

- `clove.usage`: a command line the tool can't act on; the message says what is missing.
- `clove.format`: the archive is not CLV7, is truncated, or a block fails its CRC.

## The fast engine (`fast/fast.ail`)

LZ77 (hash chain, one-step lazy matching, 1 MB window) and a tANS (FSE-style) entropy coder:
one alphabet of 289 symbols for literals and match lengths (12-bit table, two interleaved
states) and one of 42 for distance slots (10-bit table), so the decoder does one table lookup
per symbol on independent dependency chains. Extra bits are a separate forward stream. The block
starts with a version byte and the normalised counts; an older block is refused.
It is the default engine (`-m fast`); `-m lz` is the range-coded LZ with a greedy parse.

## The codec (`cm/cm.ail`; the code is the spec)

- Models: order 1, 2, 3, 4 and 6, word, word-pair and sparse hashed contexts (instruction
  contexts in machine code), each slot a bit history (a state of a 175-state machine:
  zeros seen, ones seen, last bit; old evidence halves), mapped to a probability by an
  adaptive table per order; a direct order-0 model; and a match model that follows the
  longest recent repeat of the last 5 bytes and predicts its next bit. Nibble buckets of
  16 slots with a check word, so a hash collision clears a bucket instead of mixing contexts.
- Mixer: three logistic mixers over 19 inputs (each history's logit and linear lean, the
  order-0 and match predictions, a bias), weight sets chosen by the partial byte, by the
  previous byte with the match state, and by the current word (in machine code the column
  in a 4-byte word with the byte 4 back); a second layer of three weights, its set chosen
  by the match state and the bit position, joins them; online gradient learning, skipping
  a mixer's update when its error is small.
- SSE: two stages by order-0 and order-1 context.
- Long matches: a byte whose match is at least 12 bytes long, and whose match-model slot for
  its first bit is right more than 4000 times in 4096, codes its bits while they agree with the
  match from the match model and orders 1-4 and 6 alone: two small mixers (weights by the
  expected bits so far, and by the previous byte), an SSE curve by match length and the order-1
  SSE. The other histories are not stepped. About half the work per bit, and smaller on Silesia.
- Coder: carry-less 32-bit binary arithmetic coder, 12-bit probabilities.
- Not yet: a shared learned prior across blocks, per-file
  type detection.
