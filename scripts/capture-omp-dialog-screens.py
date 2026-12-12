#!/usr/bin/env python3

from __future__ import annotations

import argparse
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
import http.server
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any


ANSI_ESCAPE_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\-_]")
DEFAULT_WIDTHS = (40, 62, 67, 120)
DEFAULT_ROWS = 32
DEFAULT_MODEL_ID = "mock-model"
DEFAULT_MODEL_NAME = "Mock Model"


def strip_ansi(text: str) -> str:
    return ANSI_ESCAPE_RE.sub("", text)


def normalize_ansi_capture(raw: str) -> str:
    lines = raw.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    while lines and not strip_ansi(lines[-1]).strip():
        lines.pop()
    return "\r\n".join(lines)


def build_models_yml(port: int, model_id: str = DEFAULT_MODEL_ID, model_name: str = DEFAULT_MODEL_NAME) -> str:
    return (
        "providers:\n"
        "  mock:\n"
        f"    baseUrl: http://127.0.0.1:{port}/v1\n"
        "    api: openai-completions\n"
        "    apiKey: dummy\n"
        "    models:\n"
        f"      - id: {model_id}\n"
        f"        name: {model_name}\n"
        "        supportsTools: true\n"
        "        contextWindow: 128000\n"
        "        maxTokens: 4096\n"
    )


def build_config_yml() -> str:
    return (
        "checkForUpdates: false\n"
        "autoTitle: false\n"
        "startup:\n"
        "  setupWizard: false\n"
        "ask:\n"
        "  timeout: 0\n"
    )


@dataclass(frozen=True)
class CaptureStep:
    id: str
    keys: tuple[str, ...]
    wait_contains: tuple[str, ...]
    expected: dict[str, Any]
    fingerprint_group: str | None = None
    wait_absent: tuple[str, ...] = ()
    text_input: str | None = None


@dataclass(frozen=True)
class Scenario:
    name: str
    prompt_key: str
    html: str
    steps: tuple[CaptureStep, ...]
    finish_keys: tuple[str, ...] = ("Escape", "Escape")


RADIO_LONG_OTHER = "custom fallback answer that wraps across narrow rows"
TEXT_LONG_VALUE = "release candidate build tag with extra details for narrow phone panes"
NOTE_LONG_VALUE = "needs extra verification before shipping across narrow phone panes"


def build_scenarios() -> list[Scenario]:
    radio_no_intro_html = (
        "<form><fieldset>"
        "<legend>Scope</legend>"
        "<p>Which package should we refactor first?</p>"
        '<label><input type="radio" name="pkg" value="Core"> Core</label>'
        '<label><input type="radio" name="pkg" value="UI"> UI</label>'
        "</fieldset></form>"
    )
    radio_intro_html = (
        "<form>"
        "<p>Review the current rollout scope before picking an option.</p>"
        "<fieldset>"
        "<legend>Scope</legend>"
        "<p>Which package should we refactor first?</p>"
        '<label><input type="radio" name="pkg" value="Core"> Core</label>'
        '<label><input type="radio" name="pkg" value="UI"> UI</label>'
        "</fieldset></form>"
    )
    text_no_intro_html = (
        "<form><fieldset>"
        "<legend>Release</legend>"
        '<label>Release version<input type="text" name="version" required placeholder="e.g. 2.1.0"></label>'
        "</fieldset></form>"
    )
    text_intro_html = (
        "<form>"
        "<p>Confirm the version tag to include in the release notes.</p>"
        "<fieldset>"
        "<legend>Release</legend>"
        '<label>Release version<input type="text" name="version" required placeholder="e.g. 2.1.0"></label>'
        "</fieldset></form>"
    )
    note_html = (
        "<form><fieldset>"
        "<legend>Scope</legend>"
        "<p>Which package should we refactor first?</p>"
        '<label><input type="radio" name="pkg" value="Core"> Core</label>'
        '<label><input type="radio" name="pkg" value="UI"> UI</label>'
        "</fieldset></form>"
    )
    checkbox_html = (
        "<form><fieldset>"
        "<legend>Features</legend>"
        "<p>Which features do you want?</p>"
        '<label><input type="checkbox" name="feat" value="Auth"> Auth &amp; SSO</label>'
        '<label><input type="checkbox" name="feat" value="Audit"> Audit logs</label>'
        '<label><input type="checkbox" name="feat" value="CJK"> 日本語サポート</label>'
        '<label><input type="checkbox" name="feat" value="Long"> Extended diagnostics and automatic layout capture</label>'
        "</fieldset></form>"
    )
    select_html = (
        "<form><fieldset>"
        "<legend>Region</legend>"
        '<label>Deployment region<select name="region" required>'
        '<option value="us-east">US East</option>'
        '<option value="eu-west">EU West</option>'
        '<option value="ap-east">AP East</option>'
        '<option value="sa-east">SA East</option>'
        "</select></label>"
        "</fieldset></form>"
    )
    multiq_html = (
        "<form>"
        "<fieldset>"
        "<legend>Pick a fruit</legend>"
        '<label><input type="radio" name="fruit" value="apple"> apple</label>'
        '<label><input type="radio" name="fruit" value="pear"> pear</label>'
        "</fieldset>"
        "<fieldset>"
        "<legend>Pick a size</legend>"
        '<label><input type="radio" name="size" value="small"> small</label>'
        '<label><input type="radio" name="size" value="large"> large</label>'
        "</fieldset>"
        "</form>"
    )

    def radio_steps(scenario_name: str, with_intro: bool) -> tuple[CaptureStep, ...]:
        group = f"{scenario_name}-open"
        base_options = ["Core", "UI", "Other (type your own)"]
        return (
            CaptureStep(
                id="dialog",
                keys=(),
                wait_contains=("Ask", "Core", "Submit"),
                fingerprint_group=group,
                expected={
                    "kind": "ompQuestion",
                    "question": "Which package should we refactor first?",
                    "options": base_options,
                    "focusedOrdinal": 1,
                },
            ),
            CaptureStep(
                id="other-short",
                keys=("Down", "Down"),
                text_input="networking",
                wait_contains=("Other:", "networking"),
                fingerprint_group=group,
                expected={
                    "kind": "ompQuestion",
                    "question": "Which package should we refactor first?",
                    "options": ["Core", "UI", "Other: networking"],
                    "focusedOrdinal": 3,
                    "inputText": "networking",
                },
            ),
            CaptureStep(
                id="other-long",
                keys=("C-u",),
                text_input=RADIO_LONG_OTHER,
                wait_contains=("Other:", "narrow"),
                wait_absent=("networking",),
                fingerprint_group=group,
                expected={
                    "kind": "ompQuestion",
                    "question": "Which package should we refactor first?",
                    "options": ["Core", "UI", f"Other: {RADIO_LONG_OTHER}"],
                    "focusedOrdinal": 3,
                    "inputText": RADIO_LONG_OTHER,
                },
            ),
            CaptureStep(
                id="submit",
                keys=("Tab",),
                wait_contains=("❯ Submit", "✓"),
                expected={
                    "kind": "ompQuestionReview",
                    "title": "Review answers",
                    "options": ["Submit"],
                    "focusedOrdinal": 1,
                    "reviewAnswers": [
                        {
                            "question": "Which package should we refactor first?",
                            "answerPrefix": "Other: custom",
                        }
                    ],
                },
            ),
        )

    def text_steps(scenario_name: str) -> tuple[CaptureStep, ...]:
        group = f"{scenario_name}-open"
        return (
            CaptureStep(
                id="empty",
                keys=(),
                wait_contains=("Ask", "Release version", "Submit"),
                fingerprint_group=group,
                expected={
                    "kind": "ompQuestion",
                    "question": "Release version",
                    "focusedOrdinal": 1,
                    "inputText": None,
                },
            ),
            CaptureStep(
                id="short",
                keys=(),
                text_input="2.1.0",
                wait_contains=("2.1.0",),
                wait_absent=("e.g. 2.1.0",),
                fingerprint_group=group,
                expected={
                    "kind": "ompQuestion",
                    "question": "Release version",
                    "focusedOrdinal": 1,
                    "inputText": "2.1.0",
                },
            ),
            CaptureStep(
                id="long",
                keys=("C-u",),
                text_input=TEXT_LONG_VALUE,
                wait_contains=("panes",),
                wait_absent=("2.1.0",),
                fingerprint_group=group,
                expected={
                    "kind": "ompQuestion",
                    "question": "Release version",
                    "focusedOrdinal": 1,
                    "inputText": TEXT_LONG_VALUE,
                },
            ),
            CaptureStep(
                id="submit",
                keys=("Tab",),
                wait_contains=("❯ Submit", "✓"),
                expected={
                    "kind": "ompQuestionReview",
                    "title": "Review answers",
                    "options": ["Submit"],
                    "focusedOrdinal": 1,
                    "reviewAnswers": [
                        {
                            "question": "Release version",
                            "answerPrefix": "release candidate build tag",
                        }
                    ],
                },
            ),
        )

    return [
        Scenario(
            name="radio-other",
            prompt_key="[[radio-other]]",
            html=radio_no_intro_html,
            steps=radio_steps("radio-other", with_intro=False),
            finish_keys=("Enter",),
        ),
        Scenario(
            name="radio-other-intro",
            prompt_key="[[radio-other-intro]]",
            html=radio_intro_html,
            steps=radio_steps("radio-other-intro", with_intro=True),
            finish_keys=("Enter",),
        ),
        Scenario(
            name="text-input",
            prompt_key="[[text-input]]",
            html=text_no_intro_html,
            steps=text_steps("text-input"),
            finish_keys=("Enter",),
        ),
        Scenario(
            name="text-input-intro",
            prompt_key="[[text-input-intro]]",
            html=text_intro_html,
            steps=text_steps("text-input-intro"),
            finish_keys=("Enter",),
        ),
        Scenario(
            name="option-note",
            prompt_key="[[option-note]]",
            html=note_html,
            steps=(
                CaptureStep(
                    id="short",
                    keys=("n",),
                    text_input="short note",
                    wait_contains=("Note for Core", "short note"),
                    fingerprint_group="option-note-open",
                    expected={
                        "kind": "ompQuestion",
                        "question": "Which package should we refactor first?",
                        "focusedOrdinal": 1,
                        "noteTarget": "Core",
                        "notesText": "short note",
                    },
                ),
                CaptureStep(
                    id="long",
                    keys=("C-u",),
                    text_input=NOTE_LONG_VALUE,
                    wait_contains=("Note for Core", "panes"),
                    wait_absent=("short note",),
                    fingerprint_group="option-note-open",
                    expected={
                        "kind": "ompQuestion",
                        "question": "Which package should we refactor first?",
                        "focusedOrdinal": 1,
                        "noteTarget": "Core",
                        "notesText": NOTE_LONG_VALUE,
                    },
                ),
                CaptureStep(
                    id="saved",
                    keys=("Enter",),
                    wait_contains=("Core", "✎"),
                    wait_absent=("Note for Core",),
                    fingerprint_group="option-note-open",
                    expected={
                        "kind": "ompQuestion",
                        "question": "Which package should we refactor first?",
                        "focusedOrdinal": 1,
                        "notesText": None,
                        "notedOrdinals": [1],
                    },
                ),
            ),
        ),
        Scenario(
            name="checkbox-wide",
            prompt_key="[[checkbox-wide]]",
            html=checkbox_html,
            steps=(
                CaptureStep(
                    id="initial",
                    keys=(),
                    wait_contains=("Ask", "Auth & SSO", "Submit"),
                    fingerprint_group="checkbox-wide-open",
                    expected={
                        "kind": "ompQuestion",
                        "question": "Which features do you want?",
                        "isMultiSelect": True,
                        "options": [
                            "Auth & SSO",
                            "Audit logs",
                            "日本語サポート",
                            "Extended diagnostics and automatic layout capture",
                            "Other (type your own)",
                        ],
                        "focusedOrdinal": 1,
                        "checked": [],
                    },
                ),
                CaptureStep(
                    id="toggled",
                    keys=("Space", "Down", "Down", "Space"),
                    wait_contains=("☑", "日本語サポート"),
                    fingerprint_group="checkbox-wide-open",
                    expected={
                        "kind": "ompQuestion",
                        "question": "Which features do you want?",
                        "isMultiSelect": True,
                        "focusedOrdinal": 3,
                        "checked": [1, 3],
                    },
                ),
            ),
        ),
        Scenario(
            name="select-dropdown",
            prompt_key="[[select-dropdown]]",
            html=select_html,
            steps=(
                CaptureStep(
                    id="closed",
                    keys=(),
                    wait_contains=("Ask", "US East", "1/4"),
                    fingerprint_group="select-dropdown-open",
                    expected={
                        "kind": "ompQuestion",
                        "question": "Deployment region",
                        "focusedOrdinal": 1,
                        "selectCurrentLabel": "US East",
                        "selectTotal": 4,
                    },
                ),
                CaptureStep(
                    id="stepped",
                    keys=("Right",),
                    wait_contains=("EU West", "2/4"),
                    fingerprint_group="select-dropdown-open",
                    expected={
                        "kind": "ompQuestion",
                        "question": "Deployment region",
                        "focusedOrdinal": 2,
                        "selectCurrentLabel": "EU West",
                        "selectTotal": 4,
                    },
                ),
            ),
        ),
        Scenario(
            name="multi-question",
            prompt_key="[[multi-question]]",
            html=multiq_html,
            steps=(
                CaptureStep(
                    id="q1",
                    keys=(),
                    wait_contains=("Ask", "Pick a fruit", "apple"),
                    expected={
                        "kind": "ompQuestion",
                        "question": "Pick a fruit",
                        "progress": "Question 1/2",
                        "options": ["apple", "pear", "Other (type your own)"],
                        "focusedOrdinal": 1,
                    },
                ),
                CaptureStep(
                    id="q2",
                    keys=("Down", "Enter"),
                    wait_contains=("Pick a size", "small", "✓"),
                    expected={
                        "kind": "ompQuestion",
                        "question": "Pick a size",
                        "progress": "Question 2/2",
                        "options": ["small", "large", "Other (type your own)"],
                        "focusedOrdinal": 1,
                    },
                ),
                CaptureStep(
                    id="submit",
                    keys=("Enter",),
                    wait_contains=("Submit", "pear", "small"),
                    expected={
                        "kind": "ompQuestionReview",
                        "title": "Review answers",
                        "options": ["Submit"],
                        "focusedOrdinal": 1,
                        "reviewAnswers": [
                            {"question": "Pick a fruit", "answer": "pear"},
                            {"question": "Pick a size", "answer": "small"},
                        ],
                    },
                ),
            ),
            finish_keys=("Enter",),
        ),
    ]


def extract_user_text(messages: list[dict[str, Any]]) -> str:
    for message in reversed(messages):
        if message.get("role") != "user":
            continue
        content = message.get("content")
        if isinstance(content, str):
            return content.strip()
        if isinstance(content, list):
            parts = [
                part.get("text", "")
                for part in content
                if isinstance(part, dict) and part.get("type") == "text"
            ]
            return "\n".join(parts).strip()
    return ""


def make_sse_chunks_for_tool_call(call_id: str, html: str, model_id: str) -> list[bytes]:
    args_json = json.dumps({"html": html}, ensure_ascii=False)
    created = 1800000000
    chunk1 = {
        "id": f"chatcmpl-{call_id}",
        "object": "chat.completion.chunk",
        "created": created,
        "model": model_id,
        "choices": [
            {
                "index": 0,
                "delta": {
                    "role": "assistant",
                    "content": None,
                    "tool_calls": [
                        {
                            "index": 0,
                            "id": call_id,
                            "type": "function",
                            "function": {"name": "ask", "arguments": args_json},
                        }
                    ],
                },
                "finish_reason": None,
            }
        ],
    }
    chunk2 = {
        "id": f"chatcmpl-{call_id}",
        "object": "chat.completion.chunk",
        "created": created,
        "model": model_id,
        "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}],
        "usage": {"prompt_tokens": 100, "completion_tokens": 20, "total_tokens": 120},
    }
    return [
        f"data: {json.dumps(chunk1, ensure_ascii=False)}\n\n".encode(),
        f"data: {json.dumps(chunk2, ensure_ascii=False)}\n\n".encode(),
        b"data: [DONE]\n\n",
    ]


def make_sse_chunks_for_text(reply_id: str, text: str, model_id: str) -> list[bytes]:
    created = 1800000000
    chunk1 = {
        "id": f"chatcmpl-{reply_id}",
        "object": "chat.completion.chunk",
        "created": created,
        "model": model_id,
        "choices": [
            {
                "index": 0,
                "delta": {"role": "assistant", "content": text},
                "finish_reason": None,
            }
        ],
    }
    chunk2 = {
        "id": f"chatcmpl-{reply_id}",
        "object": "chat.completion.chunk",
        "created": created,
        "model": model_id,
        "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
        "usage": {"prompt_tokens": 100, "completion_tokens": 10, "total_tokens": 110},
    }
    return [
        f"data: {json.dumps(chunk1, ensure_ascii=False)}\n\n".encode(),
        f"data: {json.dumps(chunk2, ensure_ascii=False)}\n\n".encode(),
        b"data: [DONE]\n\n",
    ]


@dataclass
class FakeModelState:
    scenarios_by_prompt: dict[str, Scenario]
    model_id: str = DEFAULT_MODEL_ID
    call_counter: int = 0
    tool_results: list[dict[str, Any]] = field(default_factory=list)
    lock: threading.Lock = field(default_factory=threading.Lock)

    def next_id(self) -> int:
        with self.lock:
            self.call_counter += 1
            return self.call_counter


class FakeModelServer:
    def __init__(self, scenarios: list[Scenario], model_id: str = DEFAULT_MODEL_ID) -> None:
        self.state = FakeModelState(
            scenarios_by_prompt={scenario.prompt_key: scenario for scenario in scenarios},
            model_id=model_id,
        )
        state = self.state

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, fmt: str, *args: object) -> None:
                return

            def _send_json(self, status: int, payload: dict[str, Any]) -> None:
                body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def _send_sse(self, chunks: list[bytes]) -> None:
                body = b"".join(chunks)
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self) -> None:
                if self.path.rstrip("/").endswith("/models"):
                    self._send_json(
                        200,
                        {
                            "object": "list",
                            "data": [{"id": state.model_id, "object": "model"}],
                        },
                    )
                    return
                self._send_json(404, {"error": "not found"})

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length) if length > 0 else b"{}"
                payload = json.loads(raw.decode("utf-8"))
                messages = payload.get("messages") or []
                seq = state.next_id()

                if messages and messages[-1].get("role") == "tool":
                    with state.lock:
                        state.tool_results.append(messages[-1])
                    chunks = make_sse_chunks_for_text(f"reply-{seq}", "Got your answer.", state.model_id)
                    self._send_sse(chunks)
                    return

                tools = payload.get("tools") or []
                has_ask_tool = any(
                    isinstance(tool, dict)
                    and isinstance(tool.get("function"), dict)
                    and tool["function"].get("name") == "ask"
                    for tool in tools
                )
                if not has_ask_tool:
                    chunks = make_sse_chunks_for_text(f"reply-{seq}", "", state.model_id)
                    self._send_sse(chunks)
                    return

                prompt_text = extract_user_text(messages)
                matched = next(
                    (
                        scenario
                        for key, scenario in sorted(
                            state.scenarios_by_prompt.items(), key=lambda item: len(item[0]), reverse=True
                        )
                        if key in prompt_text
                    ),
                    None,
                )
                if matched is not None:
                    chunks = make_sse_chunks_for_tool_call(f"call_{seq}", matched.html, state.model_id)
                    self._send_sse(chunks)
                    return

                chunks = make_sse_chunks_for_text(f"reply-{seq}", "", state.model_id)
                self._send_sse(chunks)

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self._server.server_address[1]
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(timeout=5)


class TmuxHarness:
    def __init__(
        self,
        tmux_bin: str,
        socket_name: str,
        session_name: str = "omp",
        subprocess_env: dict[str, str] | None = None,
    ) -> None:
        self.tmux_bin = tmux_bin
        self.socket_name = socket_name
        self.session_name = session_name
        self.subprocess_env = dict(subprocess_env) if subprocess_env is not None else None

    def _run(self, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [self.tmux_bin, "-L", self.socket_name, "-f", "/dev/null", *args],
            check=check,
            capture_output=True,
            text=True,
            env=self.subprocess_env,
        )

    def start_session(self, cols: int, rows: int, cwd: Path, env: dict[str, str], command: list[str]) -> None:
        if self.subprocess_env is None:
            self.subprocess_env = dict(env)
        cmd_args = [
            "new-session",
            "-d",
            "-s",
            self.session_name,
            "-x",
            str(cols),
            "-y",
            str(rows),
            "-c",
            str(cwd),
        ]
        for key, value in env.items():
            cmd_args.extend(["-e", f"{key}={value}"])
        cmd_args.extend(command)
        self._run(*cmd_args)

    def resize(self, cols: int, rows: int) -> None:
        self._run("resize-window", "-t", self.session_name, "-x", str(cols), "-y", str(rows))

    def send_literal(self, text: str) -> None:
        self._run("send-keys", "-t", self.session_name, "-l", "--", text)

    def send_key(self, key: str) -> None:
        self._run("send-keys", "-t", self.session_name, key)

    def capture_ansi(self) -> str:
        result = self._run("capture-pane", "-t", self.session_name, "-p", "-e")
        return result.stdout

    def kill(self) -> None:
        self._run("kill-server", check=False)


def wait_for_stable_screen(
    capture_fn: Callable[[], str],
    predicate: Callable[[str], bool],
    timeout_seconds: float,
    poll_interval: float = 0.12,
    stable_reads: int = 2,
) -> str:
    deadline = time.monotonic() + timeout_seconds
    last_raw: str | None = None
    consecutive_matches = 0
    latest_plain = ""
    while time.monotonic() < deadline:
        raw = capture_fn()
        plain = strip_ansi(raw)
        latest_plain = plain
        if predicate(plain):
            if raw == last_raw:
                consecutive_matches += 1
            else:
                consecutive_matches = 1
            last_raw = raw
            if consecutive_matches >= stable_reads:
                return raw
        else:
            last_raw = raw
            consecutive_matches = 0
        time.sleep(poll_interval)
    raise TimeoutError(f"Timed out after {timeout_seconds:.1f}s waiting for screen condition.\nLast screen:\n{latest_plain}")


def resolve_executable(value: str) -> str:
    if os.sep in value or (os.altsep and os.altsep in value):
        return os.path.abspath(value)
    return shutil.which(value) or value


def detect_omp_version(omp_bin: str) -> str:
    completed = subprocess.run(
        [omp_bin, "--version"],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    return completed.stdout.strip().splitlines()[-1].strip()


def resolve_utf8_locale() -> str:
    try:
        output = subprocess.check_output(["locale", "-a"], text=True, stderr=subprocess.DEVNULL)
        locales = {line.strip() for line in output.splitlines() if line.strip()}
        for candidate in ("C.UTF-8", "C.utf8", "en_US.UTF-8", "en_US.utf8"):
            if candidate in locales:
                return candidate
    except OSError:
        pass
    return "C.UTF-8"


def is_omp_ready(plain: str) -> bool:
    return "╰─" in plain and "128K" in plain and "Working" not in plain and "╭─ Ask" not in plain


def run_capture_matrix(
    omp_bin: str,
    tmux_bin: str,
    output_dir: Path,
    widths: list[int],
    rows: int,
    scenario_filter: set[str] | None,
    timeout_seconds: float,
) -> dict[str, Any]:
    omp_bin = resolve_executable(omp_bin)
    tmux_bin = resolve_executable(tmux_bin)
    widths = list(dict.fromkeys(widths))
    all_scenarios = build_scenarios()
    scenarios = [s for s in all_scenarios if not scenario_filter or s.name in scenario_filter]
    if not scenarios:
        available = ", ".join(s.name for s in all_scenarios)
        raise ValueError(f"No matching scenarios. Available: {available}")

    omp_version = detect_omp_version(omp_bin)
    locale_name = resolve_utf8_locale()
    output_dir.mkdir(parents=True, exist_ok=True)

    server = FakeModelServer(scenarios)
    server.start()
    manifest_entries: list[dict[str, Any]] = []

    try:
        with tempfile.TemporaryDirectory(prefix="heeler-omp-capture-") as tmp_str:
            tmp_root = Path(tmp_str).resolve()
            env = {
                "PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"),
                "TERM": "xterm-256color",
                "COLORTERM": "truecolor",
                "LC_ALL": locale_name,
                "LANG": locale_name,
                "OMP_SKIP_SETUP": "1",
            }
            command = [
                omp_bin,
                "--no-session",
                "--no-skills",
                "--no-rules",
                "--no-extensions",
                "--no-lsp",
                "--no-title",
                "--tools",
                "ask",
                "--model",
                f"mock/{DEFAULT_MODEL_ID}",
                "--api-key",
                "dummy",
            ]

            def capture_width(width: int) -> list[dict[str, Any]]:
                entries: list[dict[str, Any]] = []
                width_home = tmp_root / f"home-{width}"
                width_agent_dir = width_home / ".omp" / "agent"
                width_workspace = width_home / "workspace" / "repo"
                width_agent_dir.mkdir(parents=True)
                width_workspace.mkdir(parents=True)
                (width_agent_dir / "models.yml").write_text(build_models_yml(server.port), encoding="utf-8")
                (width_agent_dir / "config.yml").write_text(build_config_yml(), encoding="utf-8")
                width_env = {**env, "HOME": str(width_home)}
                socket_name = f"heeler-omp-{os.getpid()}-{width}-{int(time.monotonic() * 1000)}"
                harness = TmuxHarness(tmux_bin, socket_name)
                try:
                    harness.start_session(width, rows, width_workspace, width_env, command)
                    wait_for_stable_screen(harness.capture_ansi, is_omp_ready, timeout_seconds=timeout_seconds)

                    for scenario in scenarios:
                        harness.send_literal(scenario.prompt_key)
                        harness.send_key("Enter")
                        wait_for_stable_screen(
                            harness.capture_ansi,
                            lambda plain: "╭─ Ask" in plain,
                            timeout_seconds=timeout_seconds,
                        )

                        for step in scenario.steps:
                            for key in step.keys:
                                harness.send_key(key)
                                time.sleep(0.05)
                            if step.text_input is not None:
                                harness.send_literal(step.text_input)

                            def step_ready(
                                plain: str,
                                required: tuple[str, ...] = step.wait_contains,
                                forbidden: tuple[str, ...] = step.wait_absent,
                            ) -> bool:
                                return all(token in plain for token in required) and all(
                                    token not in plain for token in forbidden
                                )

                            raw_screen = wait_for_stable_screen(
                                harness.capture_ansi,
                                step_ready,
                                timeout_seconds=timeout_seconds,
                            )
                            normalized = normalize_ansi_capture(raw_screen)
                            stem = f"omp-{scenario.name}-{step.id}-{width}x{rows}"
                            filename = f"{stem}.ansi"
                            (output_dir / filename).write_text(normalized, encoding="utf-8")

                            entry: dict[str, Any] = {
                                "name": stem,
                                "file": filename,
                                "scenario": scenario.name,
                                "step": step.id,
                                "cols": width,
                                "rows": rows,
                                "expected": step.expected,
                            }
                            if step.fingerprint_group is not None:
                                entry["fingerprintGroup"] = f"{step.fingerprint_group}-{width}x{rows}"
                            entries.append(entry)

                        for finish_key in scenario.finish_keys:
                            harness.send_key(finish_key)
                            time.sleep(0.15)
                        wait_for_stable_screen(harness.capture_ansi, is_omp_ready, timeout_seconds=timeout_seconds)
                finally:
                    harness.kill()
                return entries

            max_workers = min(len(widths), max(1, os.cpu_count() or 2))
            if max_workers > 1:
                with ThreadPoolExecutor(max_workers=max_workers) as pool:
                    for entries in pool.map(capture_width, widths):
                        manifest_entries.extend(entries)
            else:
                for width in widths:
                    manifest_entries.extend(capture_width(width))
    finally:
        server.stop()

    manifest = {
        "schemaVersion": 1,
        "program": "omp",
        "ompVersion": omp_version,
        "locale": locale_name,
        "widths": widths,
        "rows": rows,
        "captures": manifest_entries,
    }
    (output_dir / "manifest.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return manifest


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Capture real Oh My Pi HTML form dialog screens against a local fake model server."
    )
    parser.add_argument("--omp", default=shutil.which("omp") or "omp", help="Path to the omp executable")
    parser.add_argument("--tmux", default=shutil.which("tmux") or "tmux", help="Path to the tmux executable")
    parser.add_argument("--output-dir", type=Path, required=True, help="Directory to write .ansi captures and manifest.json")
    parser.add_argument(
        "--widths",
        default=",".join(str(w) for w in DEFAULT_WIDTHS),
        help="Comma-separated tmux pane column widths",
    )
    parser.add_argument("--rows", type=int, default=DEFAULT_ROWS, help="tmux pane row height")
    parser.add_argument(
        "--scenarios",
        default="",
        help="Optional comma-separated subset of scenario names to run",
    )
    parser.add_argument("--timeout", type=float, default=25.0, help="Per-step wait timeout in seconds")
    return parser.parse_args(argv)


def parse_widths(raw: str) -> list[int]:
    return list(dict.fromkeys(int(part.strip()) for part in raw.split(",") if part.strip()))


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    widths = parse_widths(args.widths)
    if not widths or any(w < 40 for w in widths):
        print("Widths must be integers >= 40", file=sys.stderr)
        return 2
    scenario_filter = {part.strip() for part in args.scenarios.split(",") if part.strip()} or None
    manifest = run_capture_matrix(
        omp_bin=args.omp,
        tmux_bin=args.tmux,
        output_dir=args.output_dir,
        widths=widths,
        rows=args.rows,
        scenario_filter=scenario_filter,
        timeout_seconds=args.timeout,
    )
    print(
        f"Captured {len(manifest['captures'])} screens for {manifest['ompVersion']} "
        f"into {args.output_dir}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
