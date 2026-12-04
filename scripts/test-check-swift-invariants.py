#!/usr/bin/env python3

from __future__ import annotations

import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("check-swift-invariants.py")
SPEC = importlib.util.spec_from_file_location("check_swift_invariants", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Cannot load check-swift-invariants.py")
CHECKER = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = CHECKER
SPEC.loader.exec_module(CHECKER)


class SwiftInvariantsTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="heeler-invariants-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.write(
            "project.yml",
            """settings:
  base:
    SWIFT_VERSION: "6.0"
    SWIFT_STRICT_CONCURRENCY: complete
packages:
  GhosttyTerminal:
    url: https://github.com/Lakr233/libghostty-spm.git
    revision: "3404c8a2e6403d0a5e730eb08abdaa1c865a83e9"
""",
        )

    def write(self, rel: str, content: str) -> Path:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path

    def test_clean_fixture_passes(self) -> None:
        self.write("Sources/Heeler/App.swift", 'let x = "hello!"\nlet ok = a != b\nlet neg = !flag\n')
        self.assertEqual(CHECKER.check_repository(self.root), [])

    def test_force_unwraps_try_bang_and_as_bang_fail(self) -> None:
        self.write(
            "Sources/Heeler/Bad.swift",
            """func f(_ a: [Int]) {
    let x = a.first!
    let y = try! work()
    let z = val as! String
}
""",
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual([v.rule for v in violations], ["no-force-unwrap"] * 3)
        self.assertEqual([v.line for v in violations], [2, 3, 4])

    def test_objc_delegate_iuo_parameter_is_allowed(self) -> None:
        self.write(
            "Sources/Heeler/Web.swift",
            "func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {}\n",
        )
        self.assertEqual(CHECKER.check_repository(self.root), [])

    def test_ui_importing_heelerssh_fails_while_transport_passes(self) -> None:
        self.write("Sources/Heeler/Transport/Ok.swift", "import HeelerSSH\n")
        self.write("Sources/Heeler/Pairing/SSHPairingConnector.swift", "import HeelerSSH\n")
        self.write("Sources/Heeler/Console/BadView.swift", "import HeelerSSH\n")
        violations = CHECKER.check_repository(self.root)
        self.assertEqual(len(violations), 1)
        self.assertEqual(violations[0].rule, "ui-transport-boundary")
        self.assertTrue(violations[0].path.as_posix().endswith("Console/BadView.swift"))

    def test_hardcoded_private_key_and_userdefaults_secret_fail(self) -> None:
        self.write(
            "Sources/Heeler/Leak.swift",
            'let k = "-----BEGIN OPENSSH PRIVATE KEY-----"\nUserDefaults.standard.set(privateKey, forKey: "k")\n',
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual([v.rule for v in violations], ["no-hardcoded-secrets", "no-hardcoded-secrets"])

    def test_floating_dependency_pins_fail(self) -> None:
        self.write(
            "project.yml",
            """settings:
  base:
    SWIFT_VERSION: "6.0"
    SWIFT_STRICT_CONCURRENCY: complete
packages:
  Lib:
    url: https://example.com/lib.git
    from: "1.0.0"
""",
        )
        self.write(
            "Packages/Demo/Package.swift",
            'let d = Package.Dependency.package(url: "https://example.com/a.git", branch: "main")\n',
        )
        violations = CHECKER.check_repository(self.root)
        rules = [v.rule for v in violations]
        self.assertIn("exact-dependency-pins", rules)
        self.assertGreaterEqual(len(violations), 2)

    def test_new_ui_hosting_in_unit_tests_fails(self) -> None:
        self.write(
            "Tests/HeelerTests/HostedViewTests.swift",
            "let vc = UIHostingController(rootView: EmptyView())\n",
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual(len(violations), 1)
        self.assertEqual(violations[0].rule, "no-ui-hosting-in-unit-tests")

    def test_plugin_helper_shared_sync_and_activity_layering_and_symlinks_and_changelog(self) -> None:
        self.write("plugin/src/activity-state.js", 'import { x } from "./activity-envelope.js";\n')
        self.write("plugin/helper/shared/activity-state.js", "export const y = 1;\n")
        (self.root / "plugin" / "node_modules").symlink_to(self.root.parent)
        self.write("CHANGELOG.md", "## [Unreleased]\n- ok (PR #TBD)\n\n## [1.0.0]\n- bad (PR #TBD)\n")
        violations = CHECKER.check_repository(self.root)
        rules = [v.rule for v in violations]
        self.assertIn("plugin-helper-shared-sync", rules)
        self.assertIn("activity-state-layering", rules)
        self.assertIn("no-external-symlinks", rules)
        self.assertIn("changelog-released-placeholders", rules)

    def test_cli_on_real_repo_passes(self) -> None:
        result = subprocess.run(
            [sys.executable, str(SCRIPT)],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
