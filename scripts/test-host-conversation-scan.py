#!/usr/bin/env python3

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = [
    ROOT / "Packages/HeelerKit/Sources/HeelerCore/Transport/HostConversationScan.swift",
    ROOT / "Packages/HeelerKit/Sources/HeelerCore/Transport/RemoteFiles.swift",
]
NONCE = "0123456789abcdef01234567"
LONG_STRING_BYTES = 1024
OUTPUT_CAP = 1_048_576
DEFAULTS = {
    "windowDays": 30,
    "transcriptLimit": 20,
    "headBudget": 40,
    "claudeHeadBytes": 64 * 1024,
    "claudeTailBytes": 128 * 1024,
    "codexHeadBytes": 256 * 1024,
    "codexIndexTailBytes": 256 * 1024,
    "agyHeadBytes": 16 * 1024,
    "piHeadBytes": 16 * 1024,
    "grokSummaryBytes": 16 * 1024,
    "droidHeadBytes": 16 * 1024,
    "annotationBytes": 16 * 1024,
}

MAIN = """
import Foundation

enum HerdrHostPath {
    static let extraPATH = "$HOME/.local/bin"
}

struct Input: Decodable {
    var roots: [String: [String]]
    var windowDays: Int
    var transcriptLimit: Int
    var headBudget: Int
    var claudeHeadBytes: Int
    var claudeTailBytes: Int
    var codexHeadBytes: Int
    var codexIndexTailBytes: Int
    var agyHeadBytes: Int
    var piHeadBytes: Int
    var grokSummaryBytes: Int
    var droidHeadBytes: Int
    var annotationBytes: Int
    var nonce: String
}

let arguments = CommandLine.arguments
guard let input = try? JSONDecoder().decode(Input.self, from: Data(arguments[2].utf8)) else {
    exit(64)
}
var roots: [HostConversationScan.Program: [String]] = [:]
for (name, paths) in input.roots {
    guard let program = HostConversationScan.Program(rawValue: name) else { exit(64) }
    roots[program] = paths
}
let request = HostConversationScan.Request(
    roots: roots, windowDays: input.windowDays, transcriptLimit: input.transcriptLimit,
    headBudget: input.headBudget, claudeHeadBytes: input.claudeHeadBytes,
    claudeTailBytes: input.claudeTailBytes, codexHeadBytes: input.codexHeadBytes,
    codexIndexTailBytes: input.codexIndexTailBytes, agyHeadBytes: input.agyHeadBytes,
    piHeadBytes: input.piHeadBytes, grokSummaryBytes: input.grokSummaryBytes,
    droidHeadBytes: input.droidHeadBytes, annotationBytes: input.annotationBytes, nonce: input.nonce)

func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

switch arguments[1] {
case "script":
    do {
        FileHandle.standardOutput.write(try HostConversationScan.script(request))
    } catch {
        FileHandle.standardError.write(Data("\\(error)".utf8))
        exit(65)
    }
case "parse":
    let output = FileHandle.standardInput.readDataToEndOfFile()
    let listing: HostConversationScan.Listing
    do {
        listing = try HostConversationScan.parse(stdout: output, request: request)
    } catch {
        FileHandle.standardError.write(Data("\\(error)".utf8))
        exit(66)
    }
    var result: [String: Any] = [:]
    for (program, sections) in listing {
        result[program.rawValue] = sections.map { section -> [String: Any] in
            var listed: [String: Any] = [
                "root": section.root,
                "unreadable": section.isUnreadable,
                "index": section.indexLines.map(text),
                "entries": section.entries.map { entry -> [String: Any] in
                    var value: [String: Any] = [
                        "modified": Int(entry.modified),
                        "name": entry.name,
                        "lines": entry.lines.map(text),
                        "transcript": entry.hasTranscript,
                    ]
                    switch entry.annotation {
                    case .contents(let data)?: value["annotation"] = data.map { String(format: "%02x", $0) }.joined()
                    case .tooLarge?: value["annotation"] = "tooLarge"
                    case nil: break
                    }
                    if let folder = entry.folder { value["folder"] = folder }
                    return value
                },
            ]
            if !section.output.isEmpty { listed["output"] = section.output.map(text) }
            if !section.errors.isEmpty { listed["errors"] = section.errors.map(text) }
            if let status = section.exitStatus { listed["status"] = Int(status) }
            return listed
        }
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]))
default:
    exit(64)
}
"""


def shells() -> list[list[str]]:
    found = [["/bin/sh"]]
    for name in ("dash", "bash", "ksh"):
        path = shutil.which(name)
        if path:
            found.append([path])
    busybox = shutil.which("busybox")
    if busybox:
        found.append([busybox, "sh"])
    return found


def compact(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def shrunk(value):
    if isinstance(value, str):
        return "" if len(json.dumps(value, ensure_ascii=False).encode()) - 2 > LONG_STRING_BYTES else value
    if isinstance(value, list):
        return [shrunk(item) for item in value]
    if isinstance(value, dict):
        return {key: shrunk(item) for key, item in value.items()}
    return value


def record(kind: str, cwd: str | None = None, text: str = "hello", parent: str | None = None) -> dict:
    value = {
        "parentUuid": parent,
        "isSidechain": False,
        "type": kind,
        "message": {"role": kind, "content": text},
        "uuid": str(uuid.uuid4()),
        "sessionId": "s",
    }
    if cwd is not None:
        value["cwd"] = cwd
    return value


def title(kind: str, key: str, value: str) -> dict:
    return {"type": kind, key: value, "sessionId": "s"}


class ScanTestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.build = Path(tempfile.mkdtemp(prefix="heeler-conversation-scan-build-"))
        (cls.build / "main.swift").write_text(MAIN)
        cls.binary = cls.build / "scan"
        subprocess.run(
            ["swiftc", "-package-name", "heelerkit", *map(str, SOURCES), str(cls.build / "main.swift"), "-o", str(cls.binary)],
            check=True,
        )

    @classmethod
    def tearDownClass(cls) -> None:
        shutil.rmtree(cls.build, ignore_errors=True)

    def setUp(self) -> None:
        self.home = Path(tempfile.mkdtemp(prefix="heeler-conversation-scan-"))
        self.now = time.time()

    def tearDown(self) -> None:
        for directory, _, _ in os.walk(self.home):
            os.chmod(directory, 0o755)
        shutil.rmtree(self.home, ignore_errors=True)

    def request(self, **overrides) -> dict:
        roots = {
            "claude": [str(self.home / ".claude")],
            "codex": [str(self.home / ".codex")],
            "agy": [str(self.home / ".gemini/antigravity-cli")],
        }
        return {**DEFAULTS, "roots": roots, "nonce": NONCE, **overrides}

    def write(self, path: Path, content: str | bytes, hours_ago: float = 1) -> Path:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content.encode() if isinstance(content, str) else content)
        stamp = self.now - hours_ago * 3600
        os.utime(path, (stamp, stamp))
        return path

    def transcript(self, lines: list, folder: str = "-tmp-project", hours_ago: float = 1, session: str | None = None) -> Path:
        name = session or str(uuid.uuid4())
        body = "".join((line if isinstance(line, str) else compact(line)) + "\n" for line in lines)
        return self.write(self.home / ".claude/projects" / folder / f"{name}.jsonl", body, hours_ago)

    def script(self, request: dict) -> subprocess.CompletedProcess:
        return subprocess.run([str(self.binary), "script", json.dumps(request)], capture_output=True)

    def run_script(self, shell: list[str], request: dict) -> bytes:
        script = self.script(request)
        self.assertEqual(script.returncode, 0, script.stderr)
        result = subprocess.run(
            shell, input=script.stdout, capture_output=True, timeout=60,
            env={"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(self.home)},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, b"")
        return result.stdout

    def parse(self, raw: bytes, request: dict) -> dict:
        result = subprocess.run([str(self.binary), "parse", json.dumps(request)], input=raw, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def scan(self, shell: list[str], **overrides) -> dict:
        request = self.request(**overrides)
        return self.parse(self.run_script(shell, request), request)

    def for_each_shell(self, check) -> None:
        for shell in shells():
            with self.subTest(shell=" ".join(shell)):
                check(shell)

    def entries(self, listing: dict, program: str, section: int = 0) -> list[dict]:
        return listing[program][section]["entries"]

    def lines(self, entry: dict) -> list[dict]:
        return [json.loads(line) for line in entry["lines"]]


class ClaudeTests(ScanTestCase):
    def test_lists_the_newest_transcripts_by_last_write(self) -> None:
        newest = self.transcript([record("user", "/a")], folder="-tmp-a", hours_ago=1)
        second = self.transcript([record("user", "/b")], folder="-tmp-b", hours_ago=2)
        self.transcript([record("user", "/a")], folder="-tmp-a", hours_ago=3)

        def check(shell: list[str]) -> None:
            entries = self.entries(self.scan(shell, transcriptLimit=2), "claude")
            self.assertEqual([entry["name"] for entry in entries], [newest.name, second.name])
            self.assertEqual(entries[0]["modified"], int(newest.stat().st_mtime))
        self.for_each_shell(check)

    def test_sends_the_first_record_three_directory_records_and_the_latest_titles(self) -> None:
        first = record("attachment", "/repo")
        directory = [record("user", "/repo"), record("assistant", "/repo"), record("user", "/repo")]
        lines = [
            {"type": "permission-mode", "permissionMode": "default", "sessionId": "s"},
            first,
            record("user", ""),
            *directory,
            record("assistant", "/repo"),
            title("custom-title", "customTitle", "Old name"),
            title("ai-title", "aiTitle", "Generated"),
            title("summary", "summary", "A summary"),
            title("custom-title", "customTitle", "Renamed"),
            title("custom-title", "customTitle", ""),
        ]
        self.transcript(lines)

        def check(shell: list[str]) -> None:
            sent = self.lines(self.entries(self.scan(shell), "claude")[0])
            self.assertEqual(sent[:4], [first, *directory])
            self.assertCountEqual(
                sent[4:],
                [
                    title("custom-title", "customTitle", "Renamed"),
                    title("ai-title", "aiTitle", "Generated"),
                    title("summary", "summary", "A summary"),
                ],
            )
        self.for_each_shell(check)

    def test_empties_long_strings_and_keeps_every_line_json(self) -> None:
        line = record("user", '/tmp/a "quoted" \\ dir 路径', text="x" * 5000)
        line["message"]["content"] = [
            {"type": "text", "text": 'say "hi" ' * 400},
            {"type": "text", "text": "short \\ \"escaped\" \n line"},
            {"type": "tool_result", "content": "路径" * 400},
        ]
        line["toolUseResult"] = {"stdout": "\\" * 1100, "code": 0, "nested": ["y" * 2000, "z"]}
        self.transcript([line])

        def check(shell: list[str]) -> None:
            entry = self.entries(self.scan(shell), "claude")[0]
            self.assertEqual(self.lines(entry), [shrunk(line)])
            self.assertLess(len(entry["lines"][0]), 1200)
        self.for_each_shell(check)

    def test_reads_keys_written_with_spaces_after_colons(self) -> None:
        user = record("user", "/spaced")
        renamed = title("custom-title", "customTitle", "Spaced")
        path = self.home / ".claude/projects/-tmp-spaced" / f"{uuid.uuid4()}.jsonl"
        self.write(path, json.dumps(user) + "\n" + json.dumps(renamed) + "\n")

        def check(shell: list[str]) -> None:
            self.assertEqual(self.lines(self.entries(self.scan(shell), "claude")[0]), [user, renamed])
        self.for_each_shell(check)

    def test_reads_the_head_and_the_tail_and_drops_cut_lines(self) -> None:
        first = record("user", "/first")
        cut = record("assistant", "/cut", text="c" * 300)
        padding = [record("assistant", None, text="p" * 250) for _ in range(8)]
        late = title("custom-title", "customTitle", "Late")
        lines = [
            first,
            cut,
            title("custom-title", "customTitle", "Middle"),
            *padding,
            late,
            '{"type":"ai-title","aiTitle":"Unfinished',
        ]
        path = self.transcript(lines)
        path.write_bytes(path.read_bytes().rstrip(b"\n"))
        size = path.stat().st_size
        self.assertGreater(size, 400 + 400)

        def check(shell: list[str]) -> None:
            entry = self.entries(self.scan(shell, claudeHeadBytes=400, claudeTailBytes=400), "claude")[0]
            self.assertEqual(self.lines(entry), [first, late])
        self.for_each_shell(check)

    def test_skips_old_empty_misnamed_and_misplaced_files(self) -> None:
        kept = self.transcript([record("user", "/kept")])
        self.transcript([record("user", "/old")], hours_ago=40 * 24)
        self.write(self.home / ".claude/projects/-tmp-project" / f"{uuid.uuid4()}.jsonl", "")
        self.write(self.home / ".claude/projects/-tmp-project/notes.jsonl", compact(record("user", "/x")) + "\n")
        self.write(self.home / ".claude/projects/-tmp-project" / f"{uuid.uuid4()}.json", compact(record("user", "/x")) + "\n")
        self.write(self.home / ".claude/projects" / f"{uuid.uuid4()}.jsonl", compact(record("user", "/x")) + "\n")
        self.write(
            self.home / ".claude/projects/-tmp-project/subagents" / f"{uuid.uuid4()}.jsonl",
            compact(record("user", "/x")) + "\n",
        )

        def check(shell: list[str]) -> None:
            entries = self.entries(self.scan(shell), "claude")
            self.assertEqual([entry["name"] for entry in entries], [kept.name])
        self.for_each_shell(check)

    def test_follows_a_linked_project_folder(self) -> None:
        elsewhere = self.home / "elsewhere"
        target = self.write(elsewhere / f"{uuid.uuid4()}.jsonl", compact(record("user", "/linked")) + "\n")
        (self.home / ".claude/projects").mkdir(parents=True)
        (self.home / ".claude/projects/-tmp-linked").symlink_to(elsewhere)

        def check(shell: list[str]) -> None:
            entries = self.entries(self.scan(shell), "claude")
            self.assertEqual([entry["name"] for entry in entries], [target.name])
        self.for_each_shell(check)


class CodexTests(ScanTestCase):
    def rollout(self, thread: str, hours_ago: float, meta: dict | None = None, day: str = "2026/12/01", stamp: str = "2026-12-01T10-00-00") -> Path:
        meta = meta or {
            "timestamp": "2026-12-01T10:00:00Z",
            "type": "session_meta",
            "payload": {"id": thread, "cwd": "/work", "source": "cli", "base_instructions": {"text": "rules " * 6000}},
        }
        body = compact(meta) + "\n" + compact({"type": "response_item", "payload": {"type": "message"}}) + "\n"
        return self.write(self.home / ".codex/sessions" / day / f"rollout-{stamp}-{thread}.jsonl", body, hours_ago)

    def test_reads_line_one_of_the_newest_rollout_of_each_thread(self) -> None:
        a, b = str(uuid.uuid4()), str(uuid.uuid4())
        self.rollout(a, 5, day="2026/11/30", stamp="2026-11-30T09-00-00")
        newest_a = self.rollout(a, 1, day="2026/12/01", stamp="2026-12-01T09-00-00")
        newest_b = self.rollout(b, 2)

        def check(shell: list[str]) -> None:
            entries = self.entries(self.scan(shell), "codex")
            self.assertEqual([entry["name"] for entry in entries], [newest_a.name, newest_b.name])
            meta = self.lines(entries[0])
            self.assertEqual(len(meta), 1)
            self.assertEqual(meta[0]["payload"]["id"], a)
            self.assertEqual(meta[0]["payload"]["cwd"], "/work")
            self.assertEqual(meta[0]["payload"]["base_instructions"]["text"], "")
        self.for_each_shell(check)

    def test_stops_at_the_head_budget(self) -> None:
        threads = [str(uuid.uuid4()) for _ in range(3)]
        for index, thread in enumerate(threads):
            self.rollout(thread, index + 1)

        def check(shell: list[str]) -> None:
            entries = self.entries(self.scan(shell, headBudget=2), "codex")
            self.assertEqual(len(entries), 2)
            self.assertTrue(all(threads[index] in entries[index]["name"] for index in range(2)))
        self.for_each_shell(check)

    def test_a_first_line_longer_than_the_head_sends_no_line(self) -> None:
        self.rollout(str(uuid.uuid4()), 1)

        def check(shell: list[str]) -> None:
            entries = self.entries(self.scan(shell, codexHeadBytes=1000), "codex")
            self.assertEqual(len(entries), 1)
            self.assertEqual(entries[0]["lines"], [])
        self.for_each_shell(check)

    def test_sends_index_names_only_for_listed_threads(self) -> None:
        a, b, gone = str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4())
        self.rollout(a, 1)
        self.rollout(b, 2)
        names = [
            {"id": a, "thread_name": "First"},
            {"id": gone, "thread_name": "Not on disk"},
            {"id": b, "thread_name": "Second " + "x" * 5000},
            {"id": b, "thread_name": "Second"},
        ]
        self.write(self.home / ".codex/session_index.jsonl", "".join(compact(name) + "\n" for name in names))

        def check(shell: list[str]) -> None:
            index = self.scan(shell)["codex"][0]["index"]
            self.assertEqual([json.loads(line) for line in index], [names[0], names[3]])
        self.for_each_shell(check)

    def test_reads_only_whole_lines_from_the_index_tail(self) -> None:
        threads = [str(uuid.uuid4()) for _ in range(6)]
        for index, thread in enumerate(threads):
            self.rollout(thread, index + 1)
        names = [{"id": thread, "thread_name": f"Thread {index}"} for index, thread in enumerate(threads)]
        body = "".join(compact(name) + "\n" for name in names)
        self.write(self.home / ".codex/session_index.jsonl", body)
        tail = 150
        expected = [
            name for name in names
            if body.index(compact(name)) >= len(body) - tail
        ]
        self.assertTrue(expected)

        def check(shell: list[str]) -> None:
            index = self.scan(shell, codexIndexTailBytes=tail)["codex"][0]["index"]
            self.assertEqual([json.loads(line) for line in index], expected)
        self.for_each_shell(check)


class AgyTests(ScanTestCase):
    def setUp(self) -> None:
        super().setUp()
        self.agy = self.home / ".gemini/antigravity-cli"

    def conversation(self, hours_ago: float, transcript: list | None = None, annotation: bytes | None = None, wal_hours_ago: float | None = None) -> str:
        identifier = str(uuid.uuid4())
        self.write(self.agy / "conversations" / f"{identifier}.db", b"SQLite format 3\x00", hours_ago)
        if wal_hours_ago is not None:
            self.write(self.agy / "conversations" / f"{identifier}.db-wal", b"wal", wal_hours_ago)
        if transcript is not None:
            body = "".join(compact(line) + "\n" for line in transcript)
            self.write(self.agy / "brain" / identifier / ".system_generated/logs/transcript_full.jsonl", body)
        if annotation is not None:
            self.write(self.agy / "annotations" / f"{identifier}.pbtxt", annotation)
        return identifier

    def test_lists_conversations_by_their_newest_store_file(self) -> None:
        older = self.conversation(3)
        newer = self.conversation(10, wal_hours_ago=1)
        self.write(self.agy / "conversations/notes.db", b"x")

        def check(shell: list[str]) -> None:
            entries = self.entries(self.scan(shell), "agy")
            self.assertEqual([entry["name"] for entry in entries], [newer, older])
            wal = self.agy / "conversations" / f"{newer}.db-wal"
            self.assertEqual(entries[0]["modified"], int(wal.stat().st_mtime))
        self.for_each_shell(check)

    def test_sends_only_the_leading_system_messages_of_a_transcript(self) -> None:
        system = {"type": "SYSTEM_MESSAGE", "content": "<SYSTEM_MESSAGE>\n[Message] sender=x content=" + "s" * 6000}
        user = {"type": "USER_INPUT", "content": "<USER_REQUEST>hello</USER_REQUEST>"}
        subagent = self.conversation(1, transcript=[system, system, user, system])
        top = self.conversation(2, transcript=[user, system])
        missing = self.conversation(3)

        def check(shell: list[str]) -> None:
            entries = {entry["name"]: entry for entry in self.entries(self.scan(shell), "agy")}
            line = compact(system).encode()[:4096].decode(errors="ignore")
            self.assertEqual(entries[subagent]["lines"], [line, line])
            self.assertTrue(entries[subagent]["transcript"])
            self.assertEqual(entries[top]["lines"], [])
            self.assertTrue(entries[top]["transcript"])
            self.assertFalse(entries[missing]["transcript"])
        self.for_each_shell(check)

    def test_sends_leading_system_messages_regardless_of_key_order(self) -> None:
        preamble = "The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n"
        reordered = {"content": preamble + "[Message] sender=x content=" + "s" * 6000, "type": "SYSTEM_MESSAGE"}
        escaped = (
            '{"content": "The following is a \\u003cSYSTEM_MESSAGE\\u003e not actually sent by the user.'
            '\\n\\n\\u003cSYSTEM_MESSAGE\\u003e\\n[Message] sender=x content=' + "e" * 20000 + '", "type": "SYSTEM_MESSAGE"}'
        )
        reordered_user = {"content": "<USER_REQUEST>hello</USER_REQUEST>", "type": "USER_INPUT"}
        short_reordered = '{"content":"<SYSTEM_MESSAGE>\\n[Message] sender=x","type" : "SYSTEM_MESSAGE"}'
        subagent = self.conversation(1, transcript=[reordered, reordered_user, reordered])
        escaped_subagent = str(uuid.uuid4())
        self.write(self.agy / "conversations" / f"{escaped_subagent}.db", b"SQLite format 3\x00", 2)
        self.write(
            self.agy / "brain" / escaped_subagent / ".system_generated/logs/transcript_full.jsonl",
            escaped + "\n",
        )
        short_subagent = str(uuid.uuid4())
        self.write(self.agy / "conversations" / f"{short_subagent}.db", b"SQLite format 3\x00", 3)
        self.write(
            self.agy / "brain" / short_subagent / ".system_generated/logs/transcript_full.jsonl",
            short_reordered + "\n",
        )
        top = self.conversation(4, transcript=[reordered_user, reordered])

        def check(shell: list[str]) -> None:
            entries = {entry["name"]: entry for entry in self.entries(self.scan(shell), "agy")}
            self.assertEqual(entries[subagent]["lines"], [compact(reordered)[:4096]])
            self.assertEqual(entries[escaped_subagent]["lines"], [escaped[:4096]])
            self.assertEqual(entries[short_subagent]["lines"], [short_reordered])
            self.assertEqual(entries[top]["lines"], [])
        self.for_each_shell(check)

    def test_sends_the_annotation_or_says_it_is_too_large(self) -> None:
        contents = 'title:"Plan 路径"\n'.encode()
        titled = self.conversation(1, annotation=contents)
        large = self.conversation(2, annotation=b"x" * 100)
        bare = self.conversation(3)

        def check(shell: list[str]) -> None:
            entries = {entry["name"]: entry for entry in self.entries(self.scan(shell, annotationBytes=64), "agy")}
            self.assertEqual(entries[titled]["annotation"], contents.hex())
            self.assertEqual(entries[large]["annotation"], "tooLarge")
            self.assertNotIn("annotation", entries[bare])
        self.for_each_shell(check)


class PiTests(ScanTestCase):
    def session(self, program: str, folder: str, lines: list[dict], hours_ago: float = 1) -> Path:
        name = f"2026-12-03T01-00-00-000Z_{uuid.uuid4()}.jsonl"
        body = "".join(compact(line) + "\n" for line in lines)
        return self.write(self.home / f".{program}/agent/sessions" / folder / name, body, hours_ago)

    def test_sends_the_first_two_lines_of_the_newest_session_files(self) -> None:
        header = {"type": "session", "version": 3, "id": "s", "cwd": "/repo"}
        model = {"type": "model_change", "id": "a", "parentId": None}
        newest = self.session("pi", "--repo--", [header, model, {"type": "message", "id": "b"}], hours_ago=1)
        self.session("pi", "--repo--", [header], hours_ago=2)
        slot = {"type": "title", "v": 1, "title": "Named"}
        named = self.session("omp", "--repo--", [slot, header, model])

        def check(shell: list[str]) -> None:
            listing = self.scan(
                shell, transcriptLimit=1,
                roots={"pi": [str(self.home / ".pi/agent")], "omp": [str(self.home / ".omp/agent")]})
            pi = self.entries(listing, "pi")
            self.assertEqual([entry["name"] for entry in pi], [newest.name])
            self.assertEqual(self.lines(pi[0]), [header, model])
            omp = self.entries(listing, "omp")
            self.assertEqual([entry["name"] for entry in omp], [named.name])
            self.assertEqual(self.lines(omp[0]), [slot, header])
        self.for_each_shell(check)


class GrokTests(ScanTestCase):
    def summary(self, session: str, value: dict, folder: str = "%2Frepo", hours_ago: float = 1) -> Path:
        return self.write(
            self.home / ".grok/sessions" / folder / session / "summary.json", json.dumps(value, indent=2), hours_ago)

    def test_sends_each_session_summary_as_one_line(self) -> None:
        session = str(uuid.uuid4())
        value = {"info": {"id": session, "cwd": "/repo"}, "generated_title": "Fix it", "num_chat_messages": 4}
        self.summary(session, value)
        self.write(self.home / ".grok/sessions/%2Frepo/summary.json", json.dumps(value))

        def check(shell: list[str]) -> None:
            entries = self.entries(self.scan(shell, roots={"grok": [str(self.home / ".grok")]}), "grok")
            self.assertEqual([entry["name"] for entry in entries], [session])
            self.assertEqual(self.lines(entries[0]), [value])
        self.for_each_shell(check)

    def test_skips_a_summary_larger_than_its_budget(self) -> None:
        small = str(uuid.uuid4())
        self.summary(small, {"info": {"id": small}}, hours_ago=2)
        large = str(uuid.uuid4())
        self.summary(large, {"info": {"id": large}, "pad": "x" * 600}, hours_ago=1)

        def check(shell: list[str]) -> None:
            listing = self.scan(shell, grokSummaryBytes=200, roots={"grok": [str(self.home / ".grok")]})
            self.assertEqual([entry["name"] for entry in self.entries(listing, "grok")], [small])
        self.for_each_shell(check)


class DroidTests(ScanTestCase):
    def session(self, folder: str, prompted: bool, hours_ago: float = 1) -> tuple[Path, dict]:
        session = str(uuid.uuid4())
        start = {"type": "session_start", "id": session, "title": "New Session", "cwd": "/repo"}
        hook = {"type": "message", "message": {"role": "user", "content": [], "hookEventName": "SessionStart"}}
        notice = {"type": "message", "message": {"role": "user", "systemNotice": True,
                                                 "content": [{"type": "text", "text": "Hook settings changed"}]}}
        lines = [start, hook, notice]
        if prompted:
            lines.append({"type": "message", "message": {"role": "user", "content": [{"type": "text", "text": "Go"}]}})
        body = "".join(compact(line) + "\n" for line in lines)
        return self.write(self.home / ".factory/sessions" / folder / f"{session}.jsonl", body, hours_ago), start

    def test_sends_the_folder_and_first_line_of_prompted_sessions_only(self) -> None:
        self.session("-repo", prompted=False, hours_ago=1)
        prompted, start = self.session("-repo", prompted=True, hours_ago=2)
        self.session("repo", prompted=True, hours_ago=3)

        def check(shell: list[str]) -> None:
            listing = self.scan(shell, headBudget=1, roots={"droid": [str(self.home / ".factory")]})
            entries = self.entries(listing, "droid")
            self.assertEqual([entry["name"] for entry in entries], [prompted.name])
            self.assertEqual(entries[0]["folder"], "-repo")
            self.assertEqual(self.lines(entries[0]), [start])
        self.for_each_shell(check)


class AmpTests(ScanTestCase):
    def amp(self, script: str) -> None:
        path = self.write(self.home / ".local/bin/amp", "#!/bin/sh\n" + script)
        path.chmod(0o755)

    def installation(self, value: str = "0f1e2d3c-4b5a-6978") -> None:
        self.write(self.home / ".local/share/amp/device-id.json", json.dumps({"installationID": value}))

    def section(self, shell: list[str]) -> dict:
        return self.scan(shell, roots={"amp": [str(self.home / ".local/share/amp")]})["amp"][0]

    def test_sends_what_amp_lists_for_the_installation(self) -> None:
        self.installation()
        self.amp('printf "%s\\n" "$*" > "$HOME/args"\nprintf "[\\n  {}\\n]\\n"\necho "slow network" >&2\n')

        def check(shell: list[str]) -> None:
            section = self.section(shell)
            self.assertEqual(section["output"], ["[", "  {}", "]"])
            self.assertEqual(section["errors"], ["slow network"])
            self.assertEqual(section["status"], 0)
            self.assertEqual(
                (self.home / "args").read_text(),
                "threads list --json --limit 20 --installation-id 0f1e2d3c-4b5a-6978\n")
        self.for_each_shell(check)

    def test_sends_amps_error_and_exit_status(self) -> None:
        self.installation()
        self.amp('echo "Error: Cannot reach Amp servers." >&2\nexit 3\n')

        def check(shell: list[str]) -> None:
            section = self.section(shell)
            self.assertNotIn("output", section)
            self.assertEqual(section["errors"], ["Error: Cannot reach Amp servers."])
            self.assertEqual(section["status"], 3)
        self.for_each_shell(check)

    def test_says_why_amp_did_not_run(self) -> None:
        def check(shell: list[str]) -> None:
            self.assertNotIn("status", self.section(shell))
            self.installation("")
            self.assertEqual(self.section(shell)["status"], 2)
            self.installation()
            self.assertEqual(self.section(shell)["status"], 127)
            (self.home / ".local/share/amp/device-id.json").unlink()
        self.for_each_shell(check)


class SectionTests(ScanTestCase):
    def test_a_missing_root_is_an_empty_section(self) -> None:
        def check(shell: list[str]) -> None:
            listing = self.scan(shell)
            for program in ("claude", "codex", "agy"):
                self.assertEqual(listing[program], [{"root": self.request()["roots"][program][0], "unreadable": False, "index": [], "entries": []}])
        self.for_each_shell(check)

    @unittest.skipIf(os.geteuid() == 0, "root reads every folder")
    def test_marks_an_unreadable_folder(self) -> None:
        self.transcript([record("user", "/x")])
        projects = self.home / ".claude/projects"
        sessions = self.home / ".codex/sessions"
        sessions.mkdir(parents=True)
        os.chmod(projects, 0)
        os.chmod(sessions, 0)

        def check(shell: list[str]) -> None:
            listing = self.scan(shell)
            for program in ("claude", "codex"):
                self.assertTrue(listing[program][0]["unreadable"], program)
                self.assertEqual(listing[program][0]["entries"], [])
            self.assertFalse(listing["agy"][0]["unreadable"])
        try:
            self.for_each_shell(check)
        finally:
            os.chmod(projects, 0o755)
            os.chmod(sessions, 0o755)

    def test_keeps_each_accounts_section_in_order_under_any_path(self) -> None:
        first = self.home / "first account"
        second = self.home / "it's \"second\" $HOME `x`"
        one = self.write(first / "projects/-tmp-a" / f"{uuid.uuid4()}.jsonl", compact(record("user", "/a")) + "\n")
        two = self.write(second / "projects/-tmp-b" / f"{uuid.uuid4()}.jsonl", compact(record("user", "/b")) + "\n")

        def check(shell: list[str]) -> None:
            sections = self.scan(shell, roots={"claude": [str(first), str(second)]})["claude"]
            self.assertEqual([section["root"] for section in sections], [str(first), str(second)])
            self.assertEqual([[entry["name"] for entry in section["entries"]] for section in sections], [[one.name], [two.name]])
        self.for_each_shell(check)

    def test_output_past_the_cap_leaves_the_unfinished_program_out(self) -> None:
        heavy = "t" * 15_000
        for index in range(30):
            self.transcript(
                [
                    record("user", "/x"),
                    title("custom-title", "customTitle", heavy),
                    title("ai-title", "aiTitle", heavy),
                    title("summary", "summary", heavy),
                ],
                hours_ago=index + 1,
            )
        request = self.request(transcriptLimit=30, roots={"codex": [str(self.home / ".codex")], "claude": [str(self.home / ".claude")]})

        def check(shell: list[str]) -> None:
            raw = self.run_script(shell, request)
            self.assertEqual(len(raw), OUTPUT_CAP)
            self.assertEqual(self.parse(raw, request), {})
        self.for_each_shell(check)


class ScriptTests(ScanTestCase):
    def test_refuses_a_root_that_is_not_one_absolute_path(self) -> None:
        for root in ("relative/.claude", "/tmp/a\nb", "/tmp/../etc"):
            with self.subTest(root=root):
                self.assertEqual(self.script(self.request(roots={"claude": [root]})).returncode, 65)

    def test_refuses_a_nonce_that_could_break_the_markers(self) -> None:
        for nonce in ("", "ab-cd", "a b", "x'y"):
            with self.subTest(nonce=nonce):
                self.assertEqual(self.script(self.request(nonce=nonce)).returncode, 65)


class ParseTests(ScanTestCase):
    def raw(self, *lines: str) -> bytes:
        return ("\n".join(lines) + "\n").encode()

    def test_output_without_the_begin_marker_is_malformed(self) -> None:
        result = subprocess.run(
            [str(self.binary), "parse", json.dumps(self.request())],
            input=self.raw("P claude 0", "E claude 0"), capture_output=True,
        )
        self.assertEqual(result.returncode, 66)

    def test_reads_past_shell_noise_and_stops_at_the_end_marker(self) -> None:
        request = self.request(roots={"claude": ["/c"]})
        raw = self.raw(
            "Welcome to the Host",
            f"__HEELER_RESUME_BEGIN_{NONCE}",
            "P claude 0",
            "F 1700000000 a.jsonl",
            "L {}",
            "E claude 0",
            f"__HEELER_RESUME_END_{NONCE}",
            "P claude 0",
            "U",
            "E claude 0",
        )
        listing = self.parse(raw, request)
        self.assertEqual(
            listing["claude"],
            [{"root": "/c", "unreadable": False, "index": [], "entries": [
                {"modified": 1700000000, "name": "a.jsonl", "lines": ["{}"], "transcript": False}
            ]}],
        )

    def test_a_program_missing_any_section_end_is_left_out(self) -> None:
        request = self.request(roots={"claude": ["/c", "/d"], "codex": ["/x"]})
        raw = self.raw(
            f"__HEELER_RESUME_BEGIN_{NONCE}",
            "P claude 0",
            "E claude 0",
            "P claude 1",
            "F 1700000000 b.jsonl",
            "P codex 0",
            "E codex 0",
            f"__HEELER_RESUME_END_{NONCE}",
        )
        listing = self.parse(raw, request)
        self.assertNotIn("claude", listing)
        self.assertEqual(listing["codex"][0]["root"], "/x")

    def test_ignores_sections_and_entries_it_did_not_ask_for(self) -> None:
        request = self.request(roots={"agy": ["/g"]})
        raw = self.raw(
            f"__HEELER_RESUME_BEGIN_{NONCE}",
            "P claude 0",
            "F 1 x",
            "E claude 0",
            "P agy 3",
            "E agy 3",
            "P agy 0",
            "F 12 ../escape",
            "F nope name",
            "A zz",
            "F 12 id",
            "S",
            "A 6869",
            "E agy 0",
            f"__HEELER_RESUME_END_{NONCE}",
        )
        listing = self.parse(raw, request)
        self.assertEqual(list(listing), ["agy"])
        self.assertEqual(
            listing["agy"][0]["entries"],
            [{"modified": 12, "name": "id", "lines": [], "transcript": True, "annotation": "6869"}],
        )


if __name__ == "__main__":
    unittest.main(verbosity=2 if "-v" in sys.argv else 1)
