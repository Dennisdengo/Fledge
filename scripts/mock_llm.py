#!/usr/bin/env python3
"""Tiny OpenAI-compatible mock server used by `Fledge --selftest --mock`.

Supports per-round scripts selected by the prompt scenario, so multi-round
observation feedback and failure retry can be exercised. No third-party
dependencies."""
import json
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 18089

LINES = [
    'click "\u641c\u7d22\u6846"\n',
    'type "\u4f60\u597d"\n',
    'say "\u6f14\u793a\u5b8c\u6210\uff1a\u5df2\u5728\u5c4f\u5e55\u4e0a\u6807\u51fa\u4f4d\u7f6e"\n',
    'done "\u6f14\u793a\u7ed3\u675f"\n',
]

# Round 1 acts without finishing; round 2 is only returned when the engine
# sent a complete per-step observation (index/status/elapsed/foreground).
MULTI_FIRST = [
    'click "\u641c\u7d22\u6846"\n',
]
MULTI_SECOND = [
    'say "\u7b2c\u4e8c\u8f6e\uff1a\u5df2\u6839\u636e\u6267\u884c\u7ed3\u679c\u7ee7\u7eed"\n',
    'done "\u591a\u8f6e\u5b8c\u6210"\n',
]
MULTI_MISSING = [
    'say "\u89c2\u5bdf\u4e0a\u4e0b\u6587\u4e0d\u5b8c\u6574"\n',
    'done "\u89c2\u5bdf\u4e0a\u4e0b\u6587\u4e0d\u5b8c\u6574"\n',
]

# Round 1 targets a non-existent element so the step fails; round 2 is only
# returned when the failure + "change strategy" hint reached the model.
FAIL_FIRST = [
    'click "FledgeMissingTarget_9f3a"\n',
]
FAIL_SECOND = [
    'say "\u7b2c\u4e8c\u8f6e\uff1a\u5df2\u6536\u5230\u5931\u8d25\u5e76\u66f4\u6362\u7b56\u7565"\n',
    'done "\u5931\u8d25\u91cd\u8bd5\u5b8c\u6210"\n',
]
FAIL_NO_FEEDBACK = [
    'say "\u672a\u6536\u5230\u5931\u8d25\u53cd\u9988"\n',
    'done "\u7f3a\u5c11\u5931\u8d25\u53cd\u9988"\n',
]

# Two consecutive rounds without any parseable command: the engine must stop
# before a third request is made.
IDLE_LINES = [
    '好的，我来帮你完成这个任务。\n',
]
IDLE_THIRD = [
    'say "第三轮不应到达"\n',
    'done "空转未停止"\n',
]

# Multi-round image budget: round 1 acts, round 2 must carry exactly one
# image_url part across all messages (the latest screenshot only).
IMAGE_FIRST = [
    'click "搜索框"\n',
]
IMAGE_OK = [
    'say "多轮仅一张截图"\n',
    'done "多轮单图完成"\n',
]
IMAGE_BAD = [
    'say "截图数量异常"\n',
    'done "截图数量异常"\n',
]
IMAGE_NONE = [
    'say "缺少截图"\n',
    'done "缺少截图"\n',
]

# AX summary: the mock only confirms when the provider-supplied element
# summary (with its real label) reached the model.
AX_OK = [
    'say "已收到可交互元素摘要"\n',
    'done "摘要完成"\n',
]
AX_MISSING = [
    'say "缺少可交互元素摘要"\n',
    'done "缺少可交互元素摘要"\n',
]
PRIVATE_OK = [
    'say "隐私模式未发送摘要"\n',
    'done "隐私模式通过"\n',
]
PRIVATE_LEAK = [
    'say "隐私模式泄露摘要"\n',
    'done "隐私模式泄露摘要"\n',
]

# On-demand camera analysis: only answers when the camera system prompt and
# exactly one user image frame arrived, together with the asked question.
# Confirmation flow: round 1 requests a risky action ("发送" asks for
# confirmation in Drive mode); after a confirmation decision is observed the
# model may finish. A declined step never reaches execution.
CONFIRM_FIRST = [
    'click "发送"\n',
]
CONFIRM_OK = [
    'say "确认后已继续执行"\n',
    'done "确认流程完成"\n',
]

CAMERA_OK = [
    '这是摄像头分析：我看到你展示的是一个白色杯子，杯身上印着 TALI 标志。\n',
]
CAMERA_NO_FRAME = [
    '没有收到摄像头画面。\n',
]
CAMERA_WRONG_QUESTION = [
    '没有收到关于画面的问题。\n',
]


def message_text(msg):
    content = msg.get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(part.get("text", "") for part in content if isinstance(part, dict))
    return ""


def joined_text(body):
    return "\n".join(message_text(m) for m in body.get("messages", []))


def last_user_text(body):
    """Text of the latest user message only (scenario routing for benchmarks,
    so injected session memory in the system prompt never changes the branch)."""
    for m in reversed(body.get("messages", [])):
        if m.get("role") == "user":
            return message_text(m)
    return ""


def image_count(body):
    """Number of image_url parts across all messages in the request."""
    count = 0
    for m in body.get("messages", []):
        content = m.get("content")
        if isinstance(content, list):
            for part in content:
                if isinstance(part, dict) and part.get("type") == "image_url":
                    count += 1
    return count


def round_number(body):
    # Every completed request/response pair appends one assistant message.
    return sum(1 for m in body.get("messages", []) if m.get("role") == "assistant") + 1


def has_observation(joined):
    return ("执行结果（第" in joined) or ("Execution results (round" in joined)


def observation_complete(joined):
    if not has_observation(joined):
        return False
    has_status = ("状态：" in joined) or ("status: " in joined)
    has_elapsed = ("耗时：" in joined) or ("elapsed: " in joined)
    has_foreground = ("执行后前台：" in joined) or ("foreground after: " in joined)
    return has_status and has_elapsed and has_foreground


def has_failure_feedback(joined):
    hint = ("该命令失败，请换策略" in joined) or ("This command failed" in joined)
    return hint and ("failed" in joined)


def pick_lines(body):
    joined = joined_text(body)
    lower = joined.lower()
    rnd = round_number(body)

    # Benchmark scenarios (no artificial pause; see Handler for the sleep).
    # Decided from the current user request only, because earlier benchmark
    # prompts may now appear in the injected session-memory block.
    latest_lower = last_user_text(body).lower()
    if "bench-sse:" in latest_lower:
        m = re.search(r"bench-sse:(\d+)", latest_lower)
        total = int(m.group(1)) if m else 1000
        body_len = max(1, total - len('done ""\n'))
        payload = 'done "' + ("x" * body_len) + '"\n'
        return list(payload)
    if "bench-quick" in latest_lower:
        return ['done "ok"\n']
    if "bench-slow" in latest_lower:
        return ['say "streaming chunk %d"\n' % i for i in range(24)] + ['done "ok"\n']

    if ("隐私摘要任务" in joined) or ("private-ax task" in lower):
        leaked = ("保存草稿" in joined) or image_count(body) > 0
        return PRIVATE_LEAK if leaked else PRIVATE_OK

    # On-demand camera: the system prompt marker must be present, exactly one
    # image frame must be attached on a user turn, and the question must pass.
    if ("looking through the user's camera" in lower) or ("通过摄像头看用户展示的物品" in joined):
        if image_count(body) != 1:
            return CAMERA_NO_FRAME
        if ("手里拿的是什么" not in joined) and ("what am i holding" not in lower):
            return CAMERA_WRONG_QUESTION
        return CAMERA_OK

    if ("图片任务" in joined) or ("image-budget task" in lower):
        if rnd == 1:
            return IMAGE_FIRST
        n = image_count(body)
        if n == 1:
            return IMAGE_OK
        return IMAGE_NONE if n == 0 else IMAGE_BAD

    if ("摘要任务" in joined) or ("ax-summary task" in lower):
        rendered = ("按钮「保存草稿」" in joined) or ("button “保存草稿”" in joined) \
            or ('button "保存草稿"' in joined)
        return AX_OK if ("保存草稿" in joined and rendered) else AX_MISSING

    # Default engine scenario: try the demo script once; if its click failed
    # (no matching UI in a headless self-test), replan with a plain summary
    # instead of hopelessly repeating the same failing command forever.
    if ("测试任务" in joined) or ("engine smoke task" in lower):
        return LINES if rnd == 1 else [
            'say "\u6f14\u793a\u7ed3\u675f"\n',
            'done "\u6f14\u793a\u7ed3\u675f"\n',
        ]

    # Same-session context memory: the first instruction (no injected memory
    # yet) performs a dry-run click at (12, 34) and states its answer. The
    # follow-up instruction checks the injected memory block for the earlier
    # dialogue (seed token), the last task's key step (coordinate) and the
    # explicit preference note, then reports which parts arrived.
    if ("记忆任务" in joined) or ("memory-recall task" in lower):
        seed = "memory-seed-7f2a"
        has_memory_block = ("同一会话上下文记忆" in joined) or ("## Session memory" in joined)
        if not has_memory_block:
            return [
                'click 12 34\n',
                'say "记忆种子已记录 memory-seed-7f2a"\n',
                'done "记忆种子完成"\n',
            ]
        dialogue = 1 if ((seed in joined) and (("本会话更早的对话" in joined) or ("Earlier turns in this session" in joined))) else 0
        task_state = 1 if ("(12, 34)" in joined and (("上一次任务状态" in joined) or ("Last task state" in joined))) else 0
        pref = 1 if (("明确偏好" in joined) or ("explicit preferences" in joined)) else 0
        reply = "MEM_OK d=%d t=%d p=%d" % (dialogue, task_state, pref)
        return ['say "' + reply + '"\n', 'done "' + reply + '"\n']

    if ("确认任务" in joined) or ("confirm-task" in lower):
        if rnd == 1:
            return CONFIRM_FIRST
        return CONFIRM_OK if has_observation(joined) else [
            'say "未收到确认结果"\n',
            'done "缺少确认结果"\n',
        ]

    if ("空转任务" in joined) or ("idle-rounds task" in lower):
        return IDLE_LINES if rnd <= 2 else IDLE_THIRD

    if ("失败重试任务" in joined) or ("failure-retry task" in lower):
        if rnd == 1:
            return FAIL_FIRST
        return FAIL_SECOND if has_failure_feedback(joined) else FAIL_NO_FEEDBACK

    if ("多轮任务" in joined) or ("multi-round task" in lower):
        if rnd == 1:
            return MULTI_FIRST
        return MULTI_SECOND if observation_complete(joined) else MULTI_MISSING

    return LINES


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _read_body(self):
        length = int(self.headers.get("Content-Length", "0"))
        return json.loads(self.rfile.read(length) or b"{}")

    def _send_json(self, status, payload):
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        """OpenAI-compatible GET /models used by the unified API entry."""
        path = self.path.split("?", 1)[0].rstrip("/")
        if not path.endswith("/models"):
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        auth = self.headers.get("Authorization", "")
        token = auth[7:].strip().lower() if auth.lower().startswith("bearer ") else ""
        if (not token) or ("bad-key" in token) or ("fail-models" in token):
            self._send_json(401, {"error": {"message": "Invalid API key (mock)"}})
            return
        if "empty-models" in token:
            self._send_json(200, {"object": "list", "data": []})
            return
        if "invalid-models" in token:
            self._send_json(200, {"unexpected": True})
            return
        if "dup-models" in token:
            self._send_json(200, {"object": "list", "data": [
                {"id": "deepseek-chat", "owned_by": "mock"},
                {"id": "deepseek-chat", "owned_by": "mock"},
                {"id": "DeepSeek-Chat", "owned_by": "mock"},
                {"id": "deepseek-reasoner", "owned_by": "mock"},
                {"id": "text-embedding-3-small", "owned_by": "mock"},
                {"id": "some-vision-vl", "owned_by": "mock"},
            ]})
            return
        self._send_json(200, {"object": "list", "data": [
            {"id": "deepseek-chat", "owned_by": "mock"},
            {"id": "deepseek-reasoner", "owned_by": "mock"},
        ]})

    def do_POST(self):
        if not self.path.rstrip("/").endswith("chat/completions"):
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = self._read_body()
        if body.get("stream"):
            latest_lower = last_user_text(body).lower()
            if "bench-sse:" in latest_lower or "bench-quick" in latest_lower:
                pause = 0.0
            elif "bench-slow" in latest_lower:
                pause = 0.03
            else:
                pause = 0.08
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            self.end_headers()
            for chunk in pick_lines(body):
                payload = {"choices": [{"delta": {"content": chunk}, "index": 0}]}
                self.wfile.write(("data: " + json.dumps(payload, ensure_ascii=False) + "\n\n").encode("utf-8"))
                self.wfile.flush()
                if pause:
                    time.sleep(pause)
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
        else:
            reply = "\u8fde\u63a5\u6210\u529f"
            payload = {"choices": [{"message": {"role": "assistant", "content": reply}, "index": 0}]}
            data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)


class MockServer(ThreadingHTTPServer):
    # URLSession keeps HTTP/1.1 connections alive; a single-threaded server
    # would block new requests behind an idle keep-alive socket and make the
    # engine tests flaky, so handle each connection on its own thread.
    daemon_threads = True
    allow_reuse_address = True


if __name__ == "__main__":
    server = MockServer(("127.0.0.1", PORT), Handler)
    print(f"mock llm listening on http://127.0.0.1:{PORT}/v1", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
