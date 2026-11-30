# Clove design note (draft 2026-10-25)

## Status (2026-10-25)

| Part | State |
|---|---|
| CLV2 container: index at the front, independent blocks, CRC32 per block | implemented |
| Engine `fast` (LZ77 + LZMA-style range-coded model) | implemented; ratio below 7-Zip's |
| Engine `max` (context mixing: 8 hashed contexts, match model, 2 mixers, 2 SSE) | implemented; 8.7% below 7z -mx9 on enwik8 (20 MB), far slower |
| `a`, `x`, `l`, `t`, `bench`, `read --range`, `--json` on `l` and `t`, rule IDs in errors | implemented |
| Validated index parsing, path-safety rules, archive-level tests | implemented |
| `grep`, `describe`, trigram index, MCP `serve` | in progress (separate branch) |
| 4 KB-aligned blocks | planned, not built |
| Shared learned prior | planned, not built |
| Per-block automatic engine choice | planned (the engine byte exists; the writer uses `-m`) |
| Executable filters (chosen per block from content) and delta filter for sampled data | implemented |
| RIP-relative (x86-64) and ADRP (ARM64) conversions | implemented (conditional jumps measured worse) |
| Deflate-inside recompression | planned |

Everything below "The design" describes the target; the table says what exists.

Goal (Kaleb, 2026-10-25): a novel compression algorithm for modern hardware, with
AI-first features such as grep, designed SSD-first. All AIL, integer-only, so output
is identical on every machine.

## Why existing archivers fit the wrong machine

7-Zip, xz and zstd were shaped by spinning disks and one fast core: one long stream,
decode in order, an index (if any) at the end. A modern machine has an NVMe drive that
reads multi-GB/s at deep queues, 8+ cores, and an AI agent that wants "the 3 files that
mention X", not the whole archive.

## The design

1. **Independent small blocks, 4 KB aligned.** Default 128 KB raw, each block starts
   on a 4 KB boundary so reads are page and direct-I/O friendly and any block decodes
   with one read. A block index (offset, raw/packed length, CRC, flags) sits in a
   fixed-size footer *and* is repeated at the start, so a reader needs one seek.
2. **Shared learned prior.** Small blocks normally lose ratio because each starts with
   an empty model. Clove trains a compact prior (order-1/2 tables, a dictionary of the
   most useful strings, mixer weights) from a sample of the archive once, stores it in
   the header, and every block starts from it. Blocks stay independent, parallel and
   random-access, and recover most of the cross-block context a solid stream had.
3. **Two engines per block, chosen by the writer.** `fast`: LZ with a long dictionary
   from the prior plus a table-driven entropy coder, built to decode at SSD speed.
   `max`: the context-mixing engine already in `cm/`, for cold data. A flag per block
   lets one archive mix both (hot files fast, archives of logs max).
4. **Compressed-domain grep.** Each block carries a small trigram Bloom filter in the
   index. `grep` reads the index, skips blocks that cannot match, and decodes only the
   rest, all blocks in parallel. An agent can ask "which files contain X" in
   milliseconds on an archive it never extracted.
5. **Agent interface.** Every command has `--json`; errors cite a rule ID and a fix;
   `describe` prints the archive's files, types and index; `read FILE --range A:B`
   decodes only the blocks covering the range; `serve` exposes add/list/read/grep as
   MCP tools.

## What is novel

The combination: prior-primed independent blocks (solid-stream ratio with random access),
per-block engine choice, and a trigram index that makes search a compressed-domain
operation. Each part exists somewhere; the archive format that joins them for
SSD-and-agent workloads does not.

## Open choices

See the decision cards in the Clove thread: engine tiering, block size, prior training.

## Rejected

- One solid CM stream: best ratio, but 0.5 MB/s decode and no random access.
- zstd-style frame with an external dictionary file: the dictionary must travel
  separately; we embed the prior.
- A separate index file: easily lost; the index lives in the archive.

## rANS coders (opt v2 step V2a, 2026-11-09)

`rans/rans.ail` holds the two entropy coders the planned opt v2 codec needs; no archive format uses them yet.
- Static: normalised counts (total 2^12), FSE spread, one table lookup per symbol, two interleaved 32-bit states, byte-wise renormalisation.
- Adaptive: 16-symbol (nibble) tables per context, one state. The probabilities keep a total of exactly 2^16 and move 1/32 toward each coded symbol. Rejected: counts with increment 32 halved when the total passes 2^12. Byte-wise rANS renormalises exactly only when the total divides the state range, so a halved count table (an arbitrary total) cannot be coded by it; a bit-wise or range-coder fallback would give up the speed rANS is chosen for.
- Tests: round trips on random, skewed and single-symbol streams for both, and a speed test that prints MB/s on 8 MB of nibbles.

## Decode memory and engine scratch census (2026-11-29)

Measured in a 4-core Linux cloud container at the AIL pin 8db7cc76. Corpora: 64 MB of synthetic logs
(the generator in tools/bench-matrix.sh), 64 MB of ELF files, 16 MB of logs for max. Peak is RSS; times are medians.

**Decode path.** `decode` returns `bytes` per block (converted on the worker), so `x` writes a block that is one
file's piece with no copy and slices the rest once; the old path held a `List[u8]` per block of a 64-block batch and
copied each piece twice (`blk[lo..hi]`, then `bytes.from_list`). `t` keeps no decoded bytes (`keep` false), `read`
joins only the needed piece of each block, `grep` uses the blocks as they come. Batches are `decode_batch()`: two
blocks per pool thread, 4 to 64. Archives are unchanged.

Medians of 7 to 11 runs, peak as median (and the worst run where it differs much).

| archive | threads | x before | x after | t before | t after |
|---|---:|---:|---:|---:|---:|
| logs, fast | 1 | 0.48 s, 349 MB | 0.35 s, 48 MB | 0.41 s, 222 MB | 0.32 s, 35 MB |
| logs, fast | 4 | 0.20 s, 272 MB | 0.16 s, 91 MB (195) | 0.17 s, 276 MB | 0.16 s, 132 MB |
| ELF, fast | 1 | 0.67 s, 334 MB | 0.56 s, 58 MB | 0.63 s, 272 MB | 0.52 s, 39 MB |
| ELF, fast | 4 | 0.30 s, 328 MB | 0.28 s, 146 MB (234) | 0.25 s, 320 MB | 0.25 s, 144 MB |
| logs, opt | 1 | 1.13 s, 348 MB | 1.04 s, 45 MB | 1.06 s, 220 MB | 1.01 s, 37 MB |
| logs, opt | 4 | 0.39 s, 279 MB | 0.40 s, 89 MB (253) | 0.34 s, 240 MB | 0.35 s, 137 MB |

Rejected: four blocks per thread (8 to 64). At 4 threads it is about 5% faster on `x` but peaks near 130 MB.
The targets of the plan (3x at 4 threads, 100 MB) are not both met: fast extract is 2.2x and 4-thread peaks vary by run
(the collector runs when allocation passes 32 MB or 3x live, and four threads allocate past that before it stops them).
Live data at 4 threads stays under 15 MB. Max mode is bound by the cm model (about 110 MB per block in flight).

**Engine census.** One block per run, 1 thread (a small harness, not committed: read a block, run one engine).
"Live" is the largest live set the collector saw with `AIL_LEAK=1 AIL_GC_STATS=1` (a collection every 4 MiB), in MB.
The `none` rows are the harness itself (it reads the block and returns it; see the AIL note below).

| block | engine | compress live / peak RSS | decompress live / peak RSS |
|---|---|---:|---:|
| 1 MB logs | none | 10 / 12 | 9 / 11 |
| 1 MB logs | fast | 18 / 30 | 2 / 8 |
| 1 MB logs | lz 5 | 20 / 25 | 1 / 8 |
| 1 MB logs | opt | 22 / 25 | 0 / 8 |
| 1 MB logs | cm | 54 / 70 | 45 / 62 |
| 4 MB logs | fast | 72 / 145 | 9 / 16 |
| 4 MB logs | lz 5 | 74 / 93 | 10 / 16 |
| 4 MB logs | cm | 120 / 139 | 79 / 109 |
| 1 MB ELF | fast | 32 / 66 | 3 / 8 |
| 1 MB ELF | lz 5 | 20 / 32 | 3 / 8 |
| 1 MB ELF | opt | 22 / 27 | 2 / 8 |
| 1 MB ELF | cm | 54 / 71 | 46 / 65 |
| 4 MB ELF | fast | 128 / 244 | 16 / 26 |
| 4 MB ELF | lz 5 | 74 / 123 | 14 / 25 |
| 4 MB ELF | opt | 76 / 94 | 13 / 24 |
| 4 MB ELF | cm | 120 / 143 | 88 / 118 |

Decoders are lean except cm. Compressors hold `List[int]` scratch at 8 bytes per element. `List[u32]`, `List[u16]`
and `List[u8]` are packed; `List[i32]` is not (AIL issue D). n is the block size, T the number of tokens (up to n).

| file, function | list | values | now | narrowed | saving at n = 4 MB |
|---|---|---|---:|---:|---:|
| fast, compress | `prev` | positions < 2^32 | 8n | u32: 4n | 16 MB |
| fast, compress | `head` | positions | 512 KiB | u32 | 256 KiB |
| fast, compress | `toks` | < 256 + 273 | 8T | u16: 2T | up to 24 MB |
| fast, compress | `dists` | < 2^32 | 8T | u32: 4T | up to 16 MB |
| fast, compress | `syms` | < 289 | 8T | u16: 2T | up to 24 MB |
| fast, compress | `dsyms` | -1..41 | 8T | u8 with 255 for -1 | up to 28 MB |
| fast, compress | `ev`, `ek` | < 2^12; 0..12 | 16 per coded symbol | u16 + u8 | up to 52 MB |
| lz, compress (level 5) | `prev` | positions | 8n | u32: 4n | 16 MB |
| lz, compress (level 5) | `head` | positions | 2 MiB | u32 | 1 MiB |
| lz, decompress | `p` (Dec) | probabilities < 2^12 | 115 KiB | u16 | small |
| cm, Model | `wa`, `wb` | weights | 195 KiB | (needs packed i32) | small |
| cm, decompress | `out` beside `m.buf` | the same bytes twice | 2n + growth | return `m.buf` | 4-8 MB |

Most of a 4 MB cm block is `t` (u8, 8 x 2^tbits: 32 MB), `a2` (u32, 65536 x 33: 8.4 MB) and `mtab` (u32, 4 MB):
already packed. Owners: fast and lz belong to the match and entropy lanes, cm to the ratio lane; this lane narrows
none of them.

**AIL note.** At the pin, a copy of a list made by `bytes.to_list()` takes 8 bytes per element: `ys := b.to_list()`
then `mut xs := ys` and a write, or returning a `List[u8]` parameter that the caller still holds, makes a 32 MB
object for 4 MB. A list made by a comprehension copies at 1 byte. `decode` therefore never binds the result of
`part.to_list()` to a `mut` variable or returns it from a function (the old `mut dec := comp`); `pack` has the same
pattern (`mut c := src`, where `src` can be `raw.to_list()`).

**Correction (2026-11-29, Q2).** `bytes.to_list()` itself allocates an 8-byte-per-element list beside the
packed one, with no copy needed (seen by logging large allocations in the runtime): 8 MB of garbage per 1 MB
block. The census harness made its block that way, so every row above includes 8n of it (32 MB at 4 MB). With a
comprehension (`[b[k] for k in 0..b.len()]`, also faster) the 4 MB block's live sets are: none 6, lz 5 28, opt 44 MB
(the finder tables became u32 in PR 41; the opt per-window arrays are a few KiB). The `cm` row about `out` is out of
date: `cm.decompress` returns `m.buf`. `pack`, `decode` and the index now build lists by comprehension
(`byte_list`). At 4 threads on 64 MB, median of 5 (opt: 3): fast add logs 852 -> 443 MB, ELF 934 -> 520 MB, opt add
logs 714 -> 469 MB, with wall 5-20% lower and the same bytes. `Writer.add` (`piece.to_list()`) and `read`
(`blk[lo..hi].to_list()`) still call it.
