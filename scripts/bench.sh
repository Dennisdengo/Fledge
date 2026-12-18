#!/bin/bash
# Fledge reproducible performance benchmark:
#   cold launch → menu-bar icon, idle / running RSS, 1000-char SSE parsing,
#   100-entry history render, memory growth over 20 consecutive tasks.
# Usage: scripts/bench.sh [--no-build] [--rounds N]
# Prints machine-readable lines: BENCH <key> <value> <unit>
set -u

ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
BUILD=1
ROUNDS="${FLEDGE_BENCH_ROUNDS:-3}"
DEFAULT_PORT=18089
LAST_PORT=18120

while [ $# -gt 0 ]; do
    case "$1" in
        --no-build) BUILD=0 ;;
        --rounds)
            shift
            if [ $# -gt 0 ]; then ROUNDS="$1"; fi
            ;;
        -h|--help)
            echo "Usage: scripts/bench.sh [--no-build] [--rounds N]"
            echo "  Builds the app, starts the mock LLM and prints BENCH metric lines."
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
    shift
done

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/fledge-bench.XXXXXX")" || exit 1
MOCK_PID=""

cleanup() {
    status=$?
    trap - EXIT INT TERM HUP
    if [ -n "${MOCK_PID}" ] && kill -0 "${MOCK_PID}" 2>/dev/null; then
        kill "${MOCK_PID}" 2>/dev/null || true
        n=0
        while kill -0 "${MOCK_PID}" 2>/dev/null && [ "${n}" -lt 40 ]; do
            sleep 0.05
            n=$((n + 1))
        done
        if kill -0 "${MOCK_PID}" 2>/dev/null; then
            kill -9 "${MOCK_PID}" 2>/dev/null || true
        fi
    fi
    rm -rf "${TMP_DIR}"
    exit "${status}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

for tool in python3 curl; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
        echo "Missing dependency: ${tool}" >&2
        exit 1
    fi
done

if [ "${BUILD}" -eq 1 ]; then
    echo "[1/4] Building the app (scripts/build_app.sh)…"
    if ! bash "${ROOT}/scripts/build_app.sh" --no-selftest; then
        echo "Build failed." >&2
        exit 1
    fi
fi

BIN="${ROOT}/.build/Fledge.app/Contents/MacOS/Fledge"
if [ ! -x "${BIN}" ]; then
    echo "Build artifact is missing or not executable: ${BIN}" >&2
    exit 1
fi

if [ "$(launchctl managername 2>/dev/null || true)" != "Aqua" ]; then
    echo "Note: not in an Aqua GUI session; launch/UI probes need a graphical login." >&2
fi

port_in_use() {
    (exec 3<>"/dev/tcp/127.0.0.1/${1}") >/dev/null 2>&1
}

PORT="${FLEDGE_BENCH_PORT:-${DEFAULT_PORT}}"
if port_in_use "${PORT}"; then
    PORT=""
    p=${DEFAULT_PORT}
    while [ "${p}" -le "${LAST_PORT}" ]; do
        if ! port_in_use "${p}"; then
            PORT="${p}"
            break
        fi
        p=$((p + 1))
    done
    if [ -z "${PORT}" ]; then
        echo "No free port in ${DEFAULT_PORT}–${LAST_PORT}." >&2
        exit 1
    fi
fi
MOCK_URL="http://127.0.0.1:${PORT}/v1"
MOCK_LOG="${TMP_DIR}/mock.log"
echo "[2/4] Starting mock LLM at ${MOCK_URL}"
python3 "${ROOT}/scripts/mock_llm.py" "${PORT}" >"${MOCK_LOG}" 2>&1 &
MOCK_PID=$!
disown "${MOCK_PID}" 2>/dev/null || true

ready=0
attempt=0
while [ "${attempt}" -lt 150 ]; do
    if ! kill -0 "${MOCK_PID}" 2>/dev/null; then break; fi
    body="$(curl -fsS --max-time 2 -H 'Content-Type: application/json' \
        -d '{"model":"mock-model","messages":[{"role":"user","content":"ping"}],"stream":false}' \
        "${MOCK_URL}/chat/completions" 2>/dev/null || true)"
    case "${body}" in
        *'"choices"'*) ready=1; break ;;
    esac
    sleep 0.1
    attempt=$((attempt + 1))
done
if [ "${ready}" -ne 1 ]; then
    echo "Mock LLM did not become ready within 15s." >&2
    tail -n 20 "${MOCK_LOG}" >&2 || true
    exit 1
fi

LOG_DIR="${ROOT}/.build/bench"
mkdir -p "${LOG_DIR}"
REPORT="${LOG_DIR}/bench-latest.log"
: > "${REPORT}"

echo "[3/4] Headless benchmark (--bench --mock ${MOCK_URL} --rounds ${ROUNDS})"
"${BIN}" --bench --mock "${MOCK_URL}" --rounds "${ROUNDS}" 2>&1 | tee -a "${REPORT}"
bench_rc=${PIPESTATUS[0]}
if [ "${bench_rc}" -ne 0 ]; then
    echo "Headless benchmark failed (exit ${bench_rc})." >&2
    exit 1
fi

echo "[4/4] GUI probes (cold launch → status icon, idle RSS)"
python3 - "${BIN}" 5 2>&1 <<'PY' | tee -a "${REPORT}"
import re, statistics, subprocess, sys, time
bin_path = sys.argv[1]
runs = int(sys.argv[2])
icons, walls = [], []
for _ in range(runs):
    t0 = time.perf_counter()
    try:
        p = subprocess.run([bin_path, "--bench-launch"], capture_output=True, text=True, timeout=20)
    except subprocess.TimeoutExpired:
        print("BENCH launch_ok 0 flag")
        sys.exit(1)
    wall = (time.perf_counter() - t0) * 1000.0
    m = re.search(r"BENCH launch_icon_ms ([0-9.]+)", p.stdout)
    if p.returncode != 0 or not m:
        print("BENCH launch_ok 0 flag")
        if p.stderr:
            sys.stderr.write(p.stderr.strip() + "\n")
        sys.exit(1)
    icons.append(float(m.group(1)))
    walls.append(wall)
print("BENCH launch_ok 1 flag")
print("BENCH launch_icon_ms %.2f ms" % statistics.median(icons))
print("BENCH launch_wall_ms %.2f ms" % statistics.median(walls))
print("BENCH launch_icon_samples %s ms" % ",".join("%.1f" % v for v in icons))
print("BENCH launch_wall_samples %s ms" % ",".join("%.1f" % v for v in walls))
PY
launch_rc=${PIPESTATUS[0]}

if [ "${launch_rc}" -ne 0 ]; then
    echo "Launch probe failed (exit ${launch_rc})." >&2
    exit 1
fi

"${BIN}" --bench-idle 2>&1 | tee -a "${REPORT}"
idle_rc=${PIPESTATUS[0]}
if [ "${idle_rc}" -ne 0 ]; then
    echo "Idle probe failed (exit ${idle_rc})." >&2
    exit 1
fi

"${BIN}" --bench-window 2>&1 | tee -a "${REPORT}"
window_rc=${PIPESTATUS[0]}
if [ "${window_rc}" -ne 0 ]; then
    echo "Window probe failed (exit ${window_rc})." >&2
    exit 1
fi

echo "Benchmark outputs saved to ${REPORT}"
exit 0
