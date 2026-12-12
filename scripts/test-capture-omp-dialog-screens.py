#!/usr/bin/env python3

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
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

    def test_parse_widths_deduplicates_preserving_order(self) -> None:
        self.assertEqual(MODULE.parse_widths("40, 62, 62, 120, 40"), [40, 62, 120])

    def test_resolve_executable_expands_relative_path(self) -> None:
        resolved = MODULE.resolve_executable("./node_modules/.bin/omp")
        self.assertEqual(resolved, os.path.abspath("./node_modules/.bin/omp"))

    def test_text_input_short_step_is_not_ready_on_placeholder_screen(self) -> None:
        scenarios = {s.name: s for s in MODULE.build_scenarios()}
        fixtures_dir = SCRIPT_PATH.resolve().parent.parent / "Tests" / "HeelerTests" / "ChatFixtures" / "screens" / "omp"
        empty_screens = [
            MODULE.strip_ansi((fixtures_dir / "omp-54-html-form-text-empty-19-5-62.ansi").read_text(encoding="utf-8")),
            MODULE.strip_ansi((fixtures_dir / "omp-45-html-form-text-a-empty.ansi").read_text(encoding="utf-8")),
        ]
        for name in ("text-input", "text-input-intro"):
            short_step = next(step for step in scenarios[name].steps if step.id == "short")
            for plain in empty_screens:
                ready = all(t in plain for t in short_step.wait_contains) and all(
                    t not in plain for t in short_step.wait_absent
                )
                self.assertFalse(ready, f"{name}/short should not match empty placeholder screen")

    def test_tmux_harness_isolates_caller_environment(self) -> None:
        tmux_bin = shutil.which("tmux")
        if tmux_bin is None:
            self.skipTest("tmux not installed")
        with tempfile.TemporaryDirectory() as tmp_str:
            tmp_dir = Path(tmp_str)
            env_dump = tmp_dir / "env.json"
            probe = tmp_dir / "probe.py"
            probe.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys, time\n"
                "with open(sys.argv[1], 'w', encoding='utf-8') as f:\n"
                "    json.dump(dict(os.environ), f)\n"
                "time.sleep(5)\n",
                encoding="utf-8",
            )
            probe.chmod(probe.stat().st_mode | stat.S_IXUSR)

            leaked_keys = ("PI_CODING_AGENT_DIR", "PI_CONFIG_DIR", "XDG_CONFIG_HOME", "NO_COLOR")
            saved = {k: os.environ.get(k) for k in leaked_keys}
            os.environ["PI_CODING_AGENT_DIR"] = "/leak/agent"
            os.environ["PI_CONFIG_DIR"] = ".leak"
            os.environ["XDG_CONFIG_HOME"] = "/leak/xdg"
            os.environ["NO_COLOR"] = "1"
            socket_name = f"heeler-env-unit-{os.getpid()}"
            harness = MODULE.TmuxHarness(tmux_bin, socket_name)
            try:
                clean_env = {
                    "PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"),
                    "HOME": str(tmp_dir),
                    "TERM": "xterm-256color",
                    "COLORTERM": "truecolor",
                    "LC_ALL": "C.UTF-8",
                    "LANG": "C.UTF-8",
                    "OMP_SKIP_SETUP": "1",
                }
                harness.start_session(40, 12, tmp_dir, clean_env, [sys.executable, str(probe), str(env_dump)])
                MODULE.wait_for_stable_screen(
                    lambda: "ready" if env_dump.exists() and env_dump.stat().st_size > 0 else "",
                    lambda plain: plain == "ready",
                    timeout_seconds=5.0,
                    poll_interval=0.05,
                    stable_reads=1,
                )
                captured_env = json.loads(env_dump.read_text(encoding="utf-8"))
                for key in leaked_keys:
                    self.assertNotIn(key, captured_env)
                self.assertEqual(captured_env.get("HOME"), str(tmp_dir))
            finally:
                harness.kill()
                for k, v in saved.items():
                    if v is None:
                        os.environ.pop(k, None)
                    else:
                        os.environ[k] = v


if __name__ == "__main__":
    unittest.main()
