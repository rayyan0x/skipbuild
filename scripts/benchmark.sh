#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: scripts/benchmark.sh <project-dir> [-- <extra cmake configure args...>]

Environment overrides:
  SKIPBUILD        path to the skipbuild binary (default: from PATH)
  GENERATOR        CMake generator (default: Ninja)
  CONFIG           CMake build type (default: Release)
  BENCH_DIR        fresh directory for build trees, logs, and results

Times three full clean builds: baseline (no launcher), first skipbuild build
with an empty cache, and a warm-cache clean rebuild. Configure time is excluded.
EOF
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ] || [ -z "${1:-}" ]; then
    usage
    exit 1
fi

PROJECT="$1"
shift
EXTRA_ARGS=()
if [ "${1:-}" = "--" ]; then
    shift
    EXTRA_ARGS=("$@")
fi

if [ ! -d "$PROJECT" ]; then
    echo "Project directory not found: $PROJECT" >&2
    exit 1
fi
PROJECT="$(cd "$PROJECT" && pwd)"
SKIPBUILD_BIN="${SKIPBUILD:-$(command -v skipbuild || true)}"
if [ -z "$SKIPBUILD_BIN" ]; then
    echo "skipbuild was not found on PATH. Set SKIPBUILD=/path/to/skipbuild." >&2
    exit 1
fi
GENERATOR="${GENERATOR:-Ninja}"
CONFIG="${CONFIG:-Release}"
if [ -n "${BENCH_DIR:-}" ]; then
    if [ -e "$BENCH_DIR" ]; then
        echo "Bench directory already exists: $BENCH_DIR. Choose a fresh BENCH_DIR." >&2
        exit 1
    fi
    mkdir -p "$BENCH_DIR"
else
    BENCH_DIR="$(mktemp -d "${TMPDIR:-/tmp}/skipbuild-benchmark.XXXXXX")"
fi

export SKIPBUILD_DIR="$BENCH_DIR/cache"

now() {
    if command -v perl >/dev/null 2>&1; then
        perl -MTime::HiRes=time -e 'printf "%.3f\n", time'
    else
        date +%s
    fi
}

configure() {
    local build_dir="$1"
    local use_skipbuild="$2"
    local log="$3"
    local args=(-S "$PROJECT" -B "$build_dir" -G "$GENERATOR" "-DCMAKE_BUILD_TYPE=$CONFIG")
    if [ "$use_skipbuild" = "1" ]; then
        args+=("-DCMAKE_C_COMPILER_LAUNCHER=$SKIPBUILD_BIN" "-DCMAKE_CXX_COMPILER_LAUNCHER=$SKIPBUILD_BIN")
    fi
    if [ "${#EXTRA_ARGS[@]}" -gt 0 ]; then
        args+=("${EXTRA_ARGS[@]}")
    fi
    if ! cmake "${args[@]}" >"$log" 2>&1; then
        cat "$log" >&2
        echo "CMake configure failed (log: $log)" >&2
        exit 1
    fi
}

measure_build() {
    local build_dir="$1"
    local name="$2"
    local log="$BENCH_DIR/$name.log"
    local start end elapsed
    start="$(now)"
    if ! cmake --build "$build_dir" --config "$CONFIG" --clean-first --parallel 2>&1 | tee "$log"; then
        echo "Build failed for $name (log: $log)" >&2
        exit 1
    fi
    end="$(now)"
    elapsed="$(awk -v a="$start" -v b="$end" 'BEGIN { printf "%.1f", b - a }')"
    M_NAMES+=("$name")
    M_SECONDS+=("$elapsed")
    M_LOGS+=("$log")
}

M_NAMES=()
M_SECONDS=()
M_LOGS=()

echo "Project:   $PROJECT"
echo "Bench dir: $BENCH_DIR"
echo "Launcher:  $SKIPBUILD_BIN"
echo

configure "$BENCH_DIR/baseline" 0 "$BENCH_DIR/baseline-configure.log"
configure "$BENCH_DIR/skipbuild" 1 "$BENCH_DIR/skipbuild-configure.log"

measure_build "$BENCH_DIR/baseline" "baseline-clean"
measure_build "$BENCH_DIR/skipbuild" "skipbuild-first-empty-cache"
measure_build "$BENCH_DIR/skipbuild" "skipbuild-clean-rebuild-warm-cache"

warm_hits="$(grep -c '\[skipbuild\].*HIT' "$BENCH_DIR/skipbuild-clean-rebuild-warm-cache.log" || true)"
if [ "$warm_hits" -lt 1 ]; then
    echo "WARNING: no '[skipbuild] ... HIT' lines found in the warm rebuild log; cache may not have been used." >&2
fi

baseline="${M_SECONDS[0]}"
warm="${M_SECONDS[2]}"
speedup="$(awk -v b="$baseline" -v w="$warm" 'BEGIN { if (w > 0) printf "%.1f", b / w; else print "0" }')"

echo
printf '%-38s %10s %8s\n' "Scenario" "Seconds" "HITs"
printf '%-38s %10s %8s\n' "baseline-clean" "${M_SECONDS[0]}" "-"
printf '%-38s %10s %8s\n' "skipbuild-first-empty-cache" "${M_SECONDS[1]}" "-"
printf '%-38s %10s %8s\n' "skipbuild-clean-rebuild-warm-cache" "$warm" "$warm_hits"
echo
echo "Clean-rebuild speedup: ${speedup}x (baseline ${baseline}s -> warm cache ${warm}s)"
