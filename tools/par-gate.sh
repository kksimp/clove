#!/bin/bash
# Clove's parallel gate: archives must be byte-identical to a reference build at every
# thread count, extraction must round-trip, and each run's wall, CPU and peak RSS is shown.
#   tools/par-gate.sh [REF]      REF: commit for the reference build (default origin/main)
# Environment: AIL (default ../ail), CORPUS (a directory of files; default 16 MB of logs
# and 16 MB of ELF files, made once in /tmp/clove-par-corpus), MODES (default fast,opt,max),
# THREADS (default 1,2,4), BLOCKS (block sizes in KB for -b, default the mode's own),
# SIZE_MB (default 16, for the made corpus).
# A last row per file checks -m fast -b 64 across the thread counts against each other.
# Prints a table, then `PAR GREEN` or `PAR RED (N)` as the last line.
set -u
cd "$(git rev-parse --show-toplevel)"
ref=${1:-origin/main}
ail_dir=$(cd "${AIL:-../ail}" && pwd)
modes=${MODES:-fast,opt,max}
threads=${THREADS:-1,2,4}
blocks=${BLOCKS:--}
tmp=$(mktemp -d /tmp/clove-par.XXXXXX)
trap 'git worktree remove --force "$tmp/ref" >/dev/null 2>&1; rm -rf "$tmp"' EXIT

corpus=${CORPUS:-}
if [ -z "$corpus" ]; then
  corpus=/tmp/clove-par-corpus
  cap=$((${SIZE_MB:-16} * 1048576))
  if [ "$(cat "$corpus/.size" 2>/dev/null)" != "$cap" ]; then
    rm -rf "$corpus" && mkdir -p "$corpus"
    awk -v n="$cap" 'BEGIN{srand(1); while (s < n) { l = sprintf("2026-10-25T12:%02d:%02d level=%s req=%d path=/api/v1/items/%d ms=%d\n", int(rand()*60), int(rand()*60), (rand()<.9?"info":"warn"), int(rand()*1e6), int(rand()*500), int(rand()*900)); printf "%s", l; s += length(l) } }' >"$corpus/logs"
    for b in /usr/bin/*; do [ -f "$b" ] && head -c 4 "$b" | grep -q $'\x7fELF\|\xcf\xfa\xed\xfe' && cat "$b"; done 2>/dev/null | head -c "$cap" >"$corpus/exe"
    echo "$cap" >"$corpus/.size"
  fi
fi

echo "building HEAD (working tree) and $ref" >&2
"$ail_dir/ail" build clove.ail -o "$tmp/new" >"$tmp/build.log" 2>&1 || { cat "$tmp/build.log"; echo "PAR RED (build)"; exit 1; }
git worktree add --detach "$tmp/ref" "$ref" >/dev/null 2>&1 || { echo "PAR RED (no $ref)"; exit 1; }
(cd "$tmp/ref" && "$ail_dir/ail" build clove.ail -o "$tmp/old") >"$tmp/build.log" 2>&1 || { cat "$tmp/build.log"; echo "PAR RED (ref build)"; exit 1; }

python3 -I - "$tmp" "$corpus" "$modes" "$threads" "$blocks" <<'EOF'
import hashlib, os, resource, shutil, subprocess, sys, time
tmp, corpus, modes, threads, blocks = sys.argv[1:6]

def run(cmd, th):
    # one child per run, so ru_maxrss is that run's peak
    env = dict(os.environ, AIL_THREADS=th)
    t = time.time()
    p = subprocess.Popen(cmd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    _, status, ru = os.wait4(p.pid, 0)
    return os.waitstatus_to_exitcode(status), time.time() - t, ru.ru_utime + ru.ru_stime, ru.ru_maxrss // 1024

def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()

fails = 0
print("| file | mode | block | threads | same bytes | add s | add cpu s | add MB | x s | x cpu s | x MB |")
print("|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|")
os.chdir(corpus)
for f in sorted(x for x in os.listdir(".") if not x.startswith(".")):
    for bk in blocks.split(","):
        bf = [] if bk == "-" else ["-b", bk]
        for m in modes.split(","):
            ra = f"{tmp}/ref.clove"
            if os.path.exists(ra):
                os.remove(ra)
            rc, *_ = run([f"{tmp}/old", "a", "-m", m] + bf + [ra, f], "1")
            want = sha(ra) if rc == 0 else None
            for th in threads.split(","):
                a = f"{tmp}/a.clove"
                if os.path.exists(a):
                    os.remove(a)
                rc, t, c, mb = run([f"{tmp}/new", "a", "-m", m] + bf + [a, f], th)
                same = rc == 0 and want is not None and sha(a) == want
                x = f"{tmp}/x"
                shutil.rmtree(x, ignore_errors=True)
                rc2, t2, c2, mb2 = run([f"{tmp}/new", "x", a, x], th)
                ok = rc2 == 0 and subprocess.run(["cmp", "-s", f, os.path.join(x, f)]).returncode == 0
                verdict = "yes" if same else "NO"
                if not ok:
                    verdict += ", ROUND TRIP FAILED"
                if not (same and ok):
                    fails += 1
                print(f"| {f} | {m} | {bk} | {th} | {verdict} | {t:.2f} | {c:.1f} | {mb} | {t2:.2f} | {c2:.1f} | {mb2} |", flush=True)
# The archive, search index included, must not depend on the thread count: small blocks
# make many batches, and a batch's length follows the thread count.
for f in sorted(x for x in os.listdir(".") if not x.startswith(".")):
    got = set()
    for th in threads.split(","):
        a = f"{tmp}/t.clove"
        if os.path.exists(a):
            os.remove(a)
        rc, *_ = run([f"{tmp}/new", "a", "-m", "fast", "-b", "64", a, f], th)
        got.add(sha(a) if rc == 0 else "failed " + th)
    same = len(got) == 1 and not any(g.startswith("failed") for g in got)
    if not same:
        fails += 1
    print(f"| {f} | fast | 64 | {threads} against each other | {'yes' if same else 'NO'} | | | | | | |", flush=True)
print("PAR GREEN" if fails == 0 else f"PAR RED ({fails})")
sys.exit(1 if fails else 0)
EOF
