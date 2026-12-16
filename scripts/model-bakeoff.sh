#!/usr/bin/env bash
# Local model bake-off (plan L1): scores each Ollama model on the router and writer fixtures and prints one table.
# Usage: scripts/model-bakeoff.sh [--runs N] [--judge MODEL] [--out DIR] [model ...]
#   Models default to the L1 candidates below; each must already be pulled (`ollama pull <tag>`).
#   Every model runs N times (default 2); latency is the better run (other work on the Mac only slows a run down).
#   The writer is scored twice: --no-rubric (code checks only, with the latency) and by one fixed judge for every model.
#   Thinking models run with thinking off (gpt-oss cannot turn it off, so it runs at "low").
#   Raw output goes to DIR (default build/bakeoff); nothing is deleted or pulled.
set -euo pipefail
cd "$(dirname "$0")/.."

RUNS=2
JUDGE="qwen3:14b"
OUT="build/bakeoff"
while [ $# -gt 0 ]; do
  case "$1" in
    --runs) RUNS="$2"; shift 2 ;;
    --judge) JUDGE="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    *) break ;;
  esac
done
MODELS=("$@")
[ ${#MODELS[@]} -gt 0 ] || MODELS=(qwen2.5:7b-instruct qwen3:8b qwen3:14b qwen3.5:4b qwen3.5:9b gpt-oss:20b)

CLI=.build/debug/nohands-cli
[ -x "$CLI" ] || swift build --product nohands-cli
mkdir -p "$OUT"
TAGS="$(curl -sf http://127.0.0.1:11434/api/tags)" || { echo "Ollama is not running on 127.0.0.1:11434" >&2; exit 1; }

# Memory while loaded, in GB: Ollama's own figure (`ollama ps`) and the runner's physical footprint. The larger counts.
# llama.cpp (llama-server) maps its weights from the file, so its footprint leaves them out and `ollama ps` is right;
# the MLX runner (ollama runner) keeps them in GPU buffers its footprint counts, and grows past what `ollama ps` said
# at load. The llama.cpp runner names the weights blob, the MLX runner the tag.
memory_gb() {
  local from pid ps fp
  ps="$(ollama ps | awk -v m="$1" '$1 == m { v = $3; if ($4 == "MB") v /= 1024; printf "%.1f", v }')"
  from="$(ollama show --modelfile "$1" | awk '/^FROM /{ print $2; exit }')"
  pid="$(pgrep -f -- "--model ($from|$1)( |$)" | head -1 || true)"
  fp="$([ -n "$pid" ] && footprint -p "$pid" 2>/dev/null | sed -nE 's/.*Footprint: ([0-9.]+) (MB|GB).*/\1 \2/p' | head -1 \
    | awk '{ printf "%.1f", ($2 == "GB" ? $1 : $1 / 1024) }')"
  echo "${ps:--} ${fp:--}"
}

think_for() { case "$1" in gpt-oss*) echo low ;; *) echo off ;; esac; }
judge_think="$(think_for "$JUDGE")"

for m in "${MODELS[@]}"; do
  case "$TAGS" in *"\"name\":\"$m\""*) ;; *) echo "skip $m: not pulled" >&2; continue ;; esac
  f="${m//[:\/]/_}"
  t="$(think_for "$m")"
  for r in $(seq 1 "$RUNS"); do
    echo "== $m run $r" >&2
    "$CLI" eval scripts/router-eval.json --backend local --model "$m" --think "$t" > "$OUT/$f.router.$r.txt"
    memory_gb "$m" > "$OUT/$f.ps.$r.txt"
    "$CLI" eval scripts/compose-eval.json --backend local --model "$m" --think "$t" --no-rubric > "$OUT/$f.write.$r.txt"
  done
  # Judged once: temperature 0 on both sides, and a judge swapping in and out makes this run's latency meaningless.
  "$CLI" eval scripts/compose-eval.json --backend local --model "$m" --think "$t" \
    --judge-model "$JUDGE" --judge-think "$judge_think" > "$OUT/$f.judged.txt"
done

python3 -I - "$OUT" "$RUNS" "$JUDGE" "$TAGS" "${MODELS[@]}" <<'PY'
import json, re, sys
out, runs, judge, tags, models = sys.argv[1], int(sys.argv[2]), sys.argv[3], json.loads(sys.argv[4]), sys.argv[5:]
disk = {t["name"]: t["size"] / 1e9 for t in tags["models"]}
line = re.compile(r"pass=(\d+)/(\d+) \((\d+)%\) p50=(\d+)ms p95=(\d+)ms")

def summary(path):
    try:
        last = [l for l in open(path) if l.startswith("pass=")][-1]
    except (OSError, IndexError):
        return None
    return tuple(int(x) for x in line.search(last).groups())

def best(kind, f):
    got = [s for r in range(1, runs + 1) if (s := summary(f"{out}/{f}.{kind}.{r}.txt"))]
    if not got:
        return "-", "-"
    passes = sorted({f"{s[0]}/{s[1]} ({s[2]}%)" for s in got})
    fast = min(got, key=lambda s: (s[3], s[4]))
    return ", ".join(passes), f"{fast[3]} / {fast[4]}"

print(f"| Model | Disk GB | Loaded GB | Router pass | Router p50 / p95 ms | Writer pass, checks only | Writer p50 / p95 ms | Writer pass, judge {judge} |")
print("|---|---|---|---|---|---|---|---|")
for m in models:
    f = re.sub(r"[:/]", "_", m)
    sizes = []
    for r in range(1, runs + 1):
        try:
            sizes += [float(v) for v in open(f"{out}/{f}.ps.{r}.txt").read().split() if v != "-"]
        except (OSError, ValueError):
            pass
    loaded = f"{max(sizes):.1f}" if sizes else "-"
    rp, rl = best("router", f)
    wp, wl = best("write", f)
    j = summary(f"{out}/{f}.judged.txt")
    jp = f"{j[0]}/{j[1]} ({j[2]}%)" if j else "-"
    print(f"| `{m}` | {disk.get(m, 0):.1f} | {loaded} | {rp} | {rl} | {wp} | {wl} | {jp} |")
PY
