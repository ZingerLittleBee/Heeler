#!/usr/bin/env python3

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import sys
import unittest
import urllib.request


SCRIPT_PATH = Path(__file__).resolve().parent / "capture-omp-dialog-screens.py"
SPEC = importlib.util.spec_from_file_location("capture_omp_dialog_screens", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)


class CaptureOMPDialogScreensTests(unittest.TestCase):
    def test_normalize_ansi_capture_strips_trailing_blanks_and_uses_crlf(self) -> None:
        raw = "\x1b[32mLine 1\x1b[0m\nLine 2\n\x1b[39m   \n\n"
        normalized = MODULE.normalize_ansi_capture(raw)
        self.assertEqual(normalized, "\x1b[32mLine 1\x1b[0m\r\nLine 2")

    def test_build_models_yml_and_config_yml(self) -> None:
        models = MODULE.build_models_yml(18421)
        self.assertIn("http://127.0.0.1:18421/v1", models)
        self.assertIn("api: openai-completions", models)
        self.assertIn("supportsTools: true", models)
        config = MODULE.build_config_yml()
        self.assertIn("setupWizard: false", config)
        self.assertIn("timeout: 0", config)

    def test_wait_for_stable_screen_requires_consecutive_matches(self) -> None:
        frames = iter(["loading", "╭─ Ask ╮\nframe1", "╭─ Ask ╮\nframe2", "╭─ Ask ╮\nframe2"])
        result = MODULE.wait_for_stable_screen(
            lambda: next(frames),
            lambda plain: "╭─ Ask" in plain,
            timeout_seconds=2.0,
            poll_interval=0.001,
            stable_reads=2,
        )
        self.assertEqual(result, "╭─ Ask ╮\nframe2")

    def test_fake_model_server_streams_ask_tool_call_and_tool_reply(self) -> None:
        scenarios = MODULE.build_scenarios()
        server = MODULE.FakeModelServer(scenarios)
        server.start()
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{server.port}/v1/models", timeout=5) as resp:
                models_body = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(models_body["data"][0]["id"], MODULE.DEFAULT_MODEL_ID)

            req_payload = {
                "model": MODULE.DEFAULT_MODEL_ID,
                "messages": [{"role": "user", "content": "[[radio-other]]"}],
                "tools": [{"type": "function", "function": {"name": "ask"}}],
            }
            req = urllib.request.Request(
                f"http://127.0.0.1:{server.port}/v1/chat/completions",
                data=json.dumps(req_payload).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=5) as resp:
                sse = resp.read().decode("utf-8")
            self.assertIn('"name": "ask"', sse)
            self.assertIn("Which package should we refactor first?", sse)
            self.assertIn("data: [DONE]", sse)

            aux_payload = {
                "model": MODULE.DEFAULT_MODEL_ID,
                "messages": [{"role": "user", "content": "predict next"}],
                "tools": [],
            }
            aux_req = urllib.request.Request(
                f"http://127.0.0.1:{server.port}/v1/chat/completions",
                data=json.dumps(aux_payload).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(aux_req, timeout=5) as resp:
                aux_sse = resp.read().decode("utf-8")
            self.assertIn('"content": ""', aux_sse)

            tool_payload = {
                "model": MODULE.DEFAULT_MODEL_ID,
                "messages": [
                    {"role": "user", "content": "[[radio-other]]"},
                    {"role": "tool", "tool_call_id": "call_1", "content": '{"pkg":"Core"}'},
                ],
                "tools": [{"type": "function", "function": {"name": "ask"}}],
            }
            tool_req = urllib.request.Request(
                f"http://127.0.0.1:{server.port}/v1/chat/completions",
                data=json.dumps(tool_payload).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(tool_req, timeout=5) as resp:
                tool_sse = resp.read().decode("utf-8")
            self.assertIn("Got your answer.", tool_sse)
            self.assertEqual(len(server.state.tool_results), 1)
        finally:
            server.stop()


if __name__ == "__main__":
    unittest.main()
