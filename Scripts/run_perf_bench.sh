#!/usr/bin/env bash
# 单线程无干扰「性能、逐键响应时间 & 内存峰值」自动基准脚本
# 专测真实逐键延迟（Avg/P50/P95/P99/Max、≤10ms 与 ≤16ms 单帧达标率）、整句延迟、冷启动与峰值 RSS 内存，
# 并自动对比上次同配置的涨跌。
#
# 用法:
#   bash Scripts/run_perf_bench.sh                       # 默认: 每场景 20 句（共 180 句 / ~6,200 次按键），iOS 内置版
#   bash Scripts/run_perf_bench.sh --profile both        # 同批语料同时测 iOS 内置版 + macOS 桌面万象版
#   bash Scripts/run_perf_bench.sh --per-scenario 100    # 每场景 100 句（共 900 句 / ~3 万次按键）
#   bash Scripts/run_perf_bench.sh --seed 20261230       # 固定种子做严格优化前后延迟对比
#   bash Scripts/run_perf_bench.sh --mode p26            # 仅测全拼系 (all / p26 / t9)

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PER_SCENARIO=20
SEED=""
PROFILE="ios"
MODE="all"
P26_STRENGTH="standard"
T9_STRENGTH="standard"
LABEL=""

while (($#)); do
  case "$1" in
    --per-scenario) PER_SCENARIO="${2:?missing count}"; shift 2 ;;
    --seed) SEED="${2:?missing seed}"; shift 2 ;;
    --profile) PROFILE="${2:?missing profile (ios|ios-full|desktop|both)}"; shift 2 ;;
    --mode) MODE="${2:?missing mode (all|p26|t9)}"; shift 2 ;;
    --p26-strength) P26_STRENGTH="${2:?missing strength}"; shift 2 ;;
    --t9-strength) T9_STRENGTH="${2:?missing strength}"; shift 2 ;;
    --label) LABEL="${2:?missing label}"; shift 2 ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

HISTORY_DIR="/tmp/shuishui-perf-history"
BUILD_DIR="/tmp/shuishui-perf-build"
mkdir -p "$HISTORY_DIR"

TS="$(date +%Y%m%d-%H%M%S)"
CORPUS_PATH="$HISTORY_DIR/perf-corpus-${TS}.json"

# 留足余量确保每个场景都有 >= PER_SCENARIO 句
TOTAL_GEN=$(( PER_SCENARIO * 18 ))
GEN_ARGS=(--count "$TOTAL_GEN" --mode "$MODE" --generate-only "$CORPUS_PATH")
if [[ -n "$SEED" ]]; then
  GEN_ARGS+=(--seed "$SEED")
fi
python3 "$ROOT/Scripts/run_ux_bench.py" "${GEN_ARGS[@]}"

BUILD_LOG="$HISTORY_DIR/build.log"
if ! swift build -c release --package-path "$ROOT" --scratch-path "$BUILD_DIR" --product T9Benchmark >"$BUILD_LOG" 2>&1; then
  cat "$BUILD_LOG" >&2
  exit 1
fi
BENCH_BIN="$BUILD_DIR/release/T9Benchmark"

run_profile() {
  local prof="$1"
  local run_label="${LABEL:-perf-${prof}-${TS}}"
  local out_json="$HISTORY_DIR/perf-${prof}-${TS}.json"
  local latest_link="$HISTORY_DIR/latest-perf-${prof}.json"
  local prev_json=""
  if [[ -f "$latest_link" ]]; then
    prev_json="$latest_link"
  fi

  local extra_args=()
  case "$prof" in
    ios)
      extra_args=(--no-grammar)
      ;;
    ios-full)
      extra_args=(--mandarin-full "$ROOT/Resources/Mandarin_full.t9" --no-grammar)
      ;;
    desktop)
      extra_args=(--desktop-wanxiang)
      ;;
    *)
      echo "Unsupported profile: $prof (expected ios|ios-full|desktop|both)" >&2
      exit 2
      ;;
  esac

  echo ""
  "$BENCH_BIN" \
    --json-corpus "$CORPUS_PATH" \
    --perf-bench \
    --per-scenario "$PER_SCENARIO" \
    --p26-strength "$P26_STRENGTH" \
    --t9-strength "$T9_STRENGTH" \
    --label "$run_label" \
    --dump-json "$out_json" \
    "${extra_args[@]}"

  if [[ -n "$prev_json" ]]; then
    python3 - "$prev_json" "$out_json" "$prof" <<'PY'
import json, sys
prev = json.load(open(sys.argv[1]))
curr = json.load(open(sys.argv[2]))
prof = sys.argv[3]

def fmt_delta(d, unit="ms", lower_better=True):
    sign = "+" if d >= 0 else ""
    good = (d < 0) if lower_better else (d > 0)
    mark = "↑更优" if good else ("↓变差" if d != 0 else "=")
    return f"{sign}{d:.2f}{unit} ({mark})"

pk, ck = prev["overallKeystroke"], curr["overallKeystroke"]
print(f"\n[性能对比上次 {prof} ({prev.get('label', 'prev')} -> {curr.get('label', 'curr')})]")
print(
    f"  冷启动: {curr['initMs']:.1f}ms [{fmt_delta(curr['initMs'] - prev['initMs'])}] | "
    f"峰值内存: {curr['peakRssMB']:.1f}MB [{fmt_delta(curr['peakRssMB'] - prev['peakRssMB'], 'MB')}]"
)
print(
    f"  逐键 Avg: {ck['avgMs']:.2f}ms [{fmt_delta(ck['avgMs'] - pk['avgMs'])}] | "
    f"P95: {ck['p95Ms']:.2f}ms [{fmt_delta(ck['p95Ms'] - pk['p95Ms'])}] | "
    f"P99: {ck['p99Ms']:.2f}ms [{fmt_delta(ck['p99Ms'] - pk['p99Ms'])}] | "
    f"≤10ms: {ck['under10MsPct']:.1f}% [{fmt_delta(ck['under10MsPct'] - pk['under10MsPct'], '%', lower_better=False)}]"
)
prev_sc = {s["scenario"]: s for s in prev.get("scenarios", [])}
for s in curr.get("scenarios", []):
    name = s["scenario"]
    if name not in prev_sc:
        continue
    ca, pa = s["keystroke"]["avgMs"], prev_sc[name]["keystroke"]["avgMs"]
    cp95, pp95 = s["keystroke"]["p95Ms"], prev_sc[name]["keystroke"]["p95Ms"]
    if abs(ca - pa) >= 0.1 or abs(cp95 - pp95) >= 0.2:
        print(f"    {name:12s}: 逐键Avg {pa:5.2f} -> {ca:5.2f}ms ({ca-pa:+.2f}) | P95 {pp95:5.2f} -> {cp95:5.2f}ms ({cp95-pp95:+.2f})")
PY
  else
    echo ""
    echo "[性能基线已记录] ${out_json}（下次运行将自动对比本次性能涨跌）"
  fi

  cp "$out_json" "$latest_link"
}

if [[ "$PROFILE" == "both" ]]; then
  run_profile ios
  run_profile desktop
else
  run_profile "$PROFILE"
fi

ls -t "$HISTORY_DIR"/perf-corpus-*.json 2>/dev/null | tail -n +21 | xargs -r rm -f 2>/dev/null || true
