#!/bin/bash
# Fledge one-shot test: build the app, start the mock LLM, then run --selftest.
# Usage: scripts/test.sh [--build-only] [--selftest-only]
# Exit status: 0 only when every step (and every self-test assertion) passes.

ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
BUILD_ONLY=0
SELFTEST_ONLY=0
DEFAULT_PORT=18089
LAST_PORT=18120

case "${FLEDGE_LANG:-}" in
    en*) SCRIPT_LANG="en" ;;
    zh*) SCRIPT_LANG="zh" ;;
    *)
        case "${LC_ALL:-${LANG:-}}" in
            en*|EN*) SCRIPT_LANG="en" ;;
            *) SCRIPT_LANG="zh" ;;
        esac
        ;;
esac

# Bilingual messages: L "中文" "English".
L() {
    if [ "${SCRIPT_LANG}" = "en" ]; then printf '%s' "${2}"; else printf '%s' "${1}"; fi
}

say() {
    printf '%s\n' "$(L "${1}" "${2}")"
}

usage() {
    say "用法：scripts/test.sh [--build-only] [--selftest-only]" "Usage: scripts/test.sh [--build-only] [--selftest-only]"
    say "  依次执行编译 → 启动模拟 LLM → 运行 --selftest（任一失败返回非 0）。" \
        "  Build, start the mock LLM, then run --selftest (non-zero exit on any failure)."
    say "  --build-only     只编译，不启动模拟 LLM 也不运行自测" \
        "  --build-only     only build; skip the mock LLM and self-test"
    say "  --selftest-only  使用现有构建直接自测，不重新编译" \
        "  --selftest-only  skip the build and self-test the existing app bundle"
}

case "${1:-}" in
    --build-only) BUILD_ONLY=1 ;;
    --selftest-only) SELFTEST_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    "") ;;
    *)
        say "未知参数：${1}" "Unknown argument: ${1}" >&2
        usage >&2
        exit 2
        ;;
esac

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/fledge-test.XXXXXX")" || exit 1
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

# 1. Build -------------------------------------------------------------------
if [ "${SELFTEST_ONLY}" -eq 1 ]; then
    say "[1/3] 跳过编译（--selftest-only），使用现有构建…" \
        "[1/3] Skipping build (--selftest-only); using the existing app bundle…"
else
    say "[1/3] 编译应用（scripts/build_app.sh）…" "[1/3] Building the app (scripts/build_app.sh)…"
    if ! bash "${ROOT}/scripts/build_app.sh" --no-selftest; then
        say "构建失败。" "Build failed." >&2
        exit 1
    fi
fi

BIN="${ROOT}/.build/Fledge.app/Contents/MacOS/Fledge"
if [ ! -x "${BIN}" ]; then
    say "构建产物不存在或不可执行：${BIN}" "Build artifact is missing or not executable: ${BIN}" >&2
    exit 1
fi

if [ "${BUILD_ONLY}" -eq 1 ]; then
    say "仅编译完成：${BIN}" "Build-only complete: ${BIN}"
    exit 0
fi

# 2. Dependencies & mock readiness -------------------------------------------
for tool in python3 curl; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
        say "缺少依赖：${tool}" "Missing dependency: ${tool}" >&2
        exit 1
    fi
done

# The self-test is headless (no NSApplication, no TCC permissions). Warn only
# when launched outside a GUI session so CI logs explain missing GUI features.
if [ "$(launchctl managername 2>/dev/null || true)" != "Aqua" ]; then
    say "提示：当前不在 Aqua 图形会话中；--selftest 为无界面自测，不申请任何系统权限。" \
        "Note: not in an Aqua GUI session; --selftest is headless and requests no system permissions."
fi

port_in_use() {
    (exec 3<>"/dev/tcp/127.0.0.1/${1}") >/dev/null 2>&1
}

PORT="${FLEDGE_TEST_PORT:-${DEFAULT_PORT}}"
if port_in_use "${PORT}"; then
    if [ -n "${FLEDGE_TEST_PORT:-}" ]; then
        say "端口 ${PORT} 已被占用（FLEDGE_TEST_PORT）。" "Port ${PORT} is already in use (FLEDGE_TEST_PORT)." >&2
        exit 1
    fi
    say "端口 ${DEFAULT_PORT} 已被占用，正在寻找空闲端口…" \
        "Port ${DEFAULT_PORT} is busy; looking for a free port…" >&2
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
        say "在 ${DEFAULT_PORT}–${LAST_PORT} 范围内没有空闲端口。" \
            "No free port in the range ${DEFAULT_PORT}–${LAST_PORT}." >&2
        exit 1
    fi
fi

MOCK_URL="http://127.0.0.1:${PORT}/v1"
MOCK_LOG="${TMP_DIR}/mock.log"
say "[2/3] 启动模拟 LLM：${MOCK_URL}（临时日志 ${MOCK_LOG}）" \
    "[2/3] Starting mock LLM at ${MOCK_URL} (temp log ${MOCK_LOG})"
python3 "${ROOT}/scripts/mock_llm.py" "${PORT}" >"${MOCK_LOG}" 2>&1 &
MOCK_PID=$!
disown "${MOCK_PID}" 2>/dev/null || true

# Poll the endpoint instead of sleeping a fixed time, so slow starts are safe
# and a crashing mock is reported immediately.
ready=0
attempt=0
while [ "${attempt}" -lt 150 ]; do
    if ! kill -0 "${MOCK_PID}" 2>/dev/null; then
        break
    fi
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
    say "模拟 LLM 未能在 15 秒内就绪（PID ${MOCK_PID}）。" \
        "Mock LLM did not become ready within 15s (PID ${MOCK_PID})." >&2
    if [ -s "${MOCK_LOG}" ]; then
        say "--- mock 日志 ---" "--- mock log ---" >&2
        tail -n 20 "${MOCK_LOG}" >&2 || true
    fi
    exit 1
fi

# 3. Self-test ----------------------------------------------------------------
SELFTEST_LOG="${TMP_DIR}/selftest.log"
say "[3/3] 运行自测：Fledge --selftest --mock ${MOCK_URL}" \
    "[3/3] Running self-test: Fledge --selftest --mock ${MOCK_URL}"
"${BIN}" --selftest --mock "${MOCK_URL}" 2>&1 | tee "${SELFTEST_LOG}"
test_rc=${PIPESTATUS[0]}

pass_count="$(grep -c '^  PASS  ' "${SELFTEST_LOG}" 2>/dev/null || true)"
fail_count="$(grep -c '^  FAIL  ' "${SELFTEST_LOG}" 2>/dev/null || true)"
skip_count="$(grep -c '^  SKIP  ' "${SELFTEST_LOG}" 2>/dev/null || true)"
: "${pass_count:=0}" "${fail_count:=0}" "${skip_count:=0}"

if [ "${test_rc}" -ne 0 ] || [ "${fail_count}" -ne 0 ] || ! grep -q '^== ALL PASS ==$' "${SELFTEST_LOG}"; then
    say "自测失败：退出码 ${test_rc}，通过 ${pass_count}，失败 ${fail_count}，跳过 ${skip_count}。" \
        "Self-test failed: exit code ${test_rc}, ${pass_count} passed, ${fail_count} failed, ${skip_count} skipped." >&2
    exit 1
fi

if [ "${skip_count}" -ne 0 ]; then
    say "自测通过：${pass_count} 项通过，${fail_count} 项失败，${skip_count} 项跳过（未安装本地语音运行时；完整基线为 530 项）。" \
        "Self-test passed: ${pass_count} passed, ${fail_count} failed, ${skip_count} skipped (local voice runtime not installed; full baseline is 530)."
else
    say "自测通过：${pass_count} 项通过，${fail_count} 项失败（基线 530 项）。" \
        "Self-test passed: ${pass_count} passed, ${fail_count} failed (baseline 530)."
fi
exit 0
