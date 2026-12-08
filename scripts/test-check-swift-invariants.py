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
            '// swift-tools-version: 6.0\nlet d = Package.Dependency.package(url: "https://example.com/a.git", branch: "main")\n',
        )
        violations = CHECKER.check_repository(self.root)
        rules = [v.rule for v in violations]
        self.assertEqual(rules, ["exact-dependency-pins"] * 3)

    def test_block_comment_marker_in_single_line_string_does_not_blind_scanner(self) -> None:
        self.write(
            "Sources/Heeler/Glob.swift",
            'let glob = "/*"\nlet bang = items.first!\n',
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual([(v.rule, v.line) for v in violations], [("no-force-unwrap", 2)])

    def test_block_comment_marker_in_multiline_string_does_not_blind_scanner(self) -> None:
        self.write(
            "Sources/Heeler/Multi.swift",
            'let inlineMulti = """/*"""\n'
            'let blockMulti = """\n/* bang! */\n"""\n'
            'let bad = try! run()\n',
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual([(v.rule, v.line) for v in violations], [("no-force-unwrap", 5)])

    def test_raw_strings_with_block_comment_markers_and_quotes_do_not_blind_scanner(self) -> None:
        self.write(
            "Sources/Heeler/Raw.swift",
            'let r1 = #".../*...\\"..."#\n'
            'let r2 = ##"/* "# still raw! "##\n'
            'let r3 = #""""#\n'
            'let r4 = #"""\n/*\n"""\n"""#\n'
            'let bad = val as! Int\n',
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual([(v.rule, v.line) for v in violations], [("no-force-unwrap", 8)])

    def test_string_interpolation_with_comments_and_nested_parens(self) -> None:
        self.write(
            "Sources/Heeler/Interp.swift",
            'let ok = "a \\(/* comment */ x) /*"\n'
            'let ok2 = "\\(outer(inner(1)))!"\n'
            'let bad1 = "a \\(/* comment */ items.first!) /*"\n'
            'let bad2 = #"raw \\#(/* comment */ try! work()) /*"#\n'
            'let after = other.last!\n',
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual(
            [(v.rule, v.line) for v in violations],
            [("no-force-unwrap", 3), ("no-force-unwrap", 4), ("no-force-unwrap", 5)],
        )

    def test_line_comments_nested_block_comments_and_extended_regex_literals(self) -> None:
        self.write(
            "Sources/Heeler/CommentsAndRegex.swift",
            '// glob /*\n'
            '/* outer /* inner */ still comment! */\n'
            'let re = #/"/*(?!x)/#\n'
            'let bad = items.first!\n',
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual([(v.rule, v.line) for v in violations], [("no-force-unwrap", 4)])

    def test_package_swift6_tools_version_and_v5_language_mode_checks(self) -> None:
        self.write(
            "Packages/Good/Package.swift",
            '// swift-tools-version: 6.2\n'
            '// .swiftLanguageMode(.v5)\n'
            'let s = ".swiftLanguageMode(.v5)"\n'
            'let m = .swiftLanguageMode(.v6)\n',
        )
        self.assertEqual(CHECKER.check_repository(self.root), [])

        self.write(
            "Packages/OldTools/Package.swift",
            '// swift-tools-version: 5.10\nimport PackageDescription\n',
        )
        self.write(
            "Packages/MissingTools/Package.swift",
            'import PackageDescription\n',
        )
        self.write(
            "Packages/OptDown/Package.swift",
            '// swift-tools-version: 6.0\n'
            'let target = Target.target(\n'
            '    name: "Legacy",\n'
            '    swiftSettings: [.swiftLanguageMode(.v5)]\n'
            ')\n',
        )
        self.write(
            "Packages/PkgOptDown/Package.swift",
            '// swift-tools-version: 6.2\n'
            'let package = Package(name: "Legacy", swiftLanguageModes: [.v5])\n',
        )
        violations = CHECKER.check_repository(self.root)
        summary = [(v.rule, v.path.relative_to(self.root.resolve()).as_posix(), v.line) for v in violations]
        self.assertEqual(
            summary,
            [
                ("swift6-strict-concurrency", "Packages/MissingTools/Package.swift", 1),
                ("swift6-strict-concurrency", "Packages/OldTools/Package.swift", 1),
                ("swift6-strict-concurrency", "Packages/OptDown/Package.swift", 4),
                ("swift6-strict-concurrency", "Packages/PkgOptDown/Package.swift", 2),
            ],
        )

    def test_new_ui_hosting_in_unit_tests_fails(self) -> None:
        self.write(
            "Tests/HeelerTests/HostedViewTests.swift",
            "let vc = UIHostingController(rootView: EmptyView())\n",
        )
        violations = CHECKER.check_repository(self.root)
        self.assertEqual(len(violations), 1)
        self.assertEqual(violations[0].rule, "no-ui-hosting-in-unit-tests")

    def test_suite_named_userdefaults_fail_in_app_and_package_tests(self) -> None:
        fixture = '''let marker = "/*"
// /* starts a block comment only outside a line comment.
let a = UserDefaults(suiteName: "group.app")
let b = UserDefaults.init(suiteName: "nil")
let c = UserDefaults( // report this line, not the argument line
    suiteName: /* outer /* inner */ comment */ nilSuite
)
final class Defaults: UserDefaults {
    init() {
        super.init(suiteName: "test-suite")!
    }
}
let d = UserDefaults(suiteName: nil ?? fallbackSuite)
let e = UserDefaults(suiteName: #"nil"#)
'''
        paths = [
            self.write("Packages/Demo/Tests/DemoTests/SuiteTests.swift", fixture),
            self.write("Tests/HeelerTests/Nested/SuiteTests.swift", fixture),
        ]
        violations = CHECKER.check_repository(self.root)
        self.assertEqual(
            [(v.path, v.line) for v in violations],
            [(path.resolve(), line) for path in paths for line in (3, 4, 5, 10, 13, 14)],
        )
        for violation in violations:
            self.assertEqual(violation.rule, "no-suite-userdefaults-in-tests")
            self.assertIn("InMemoryUserDefaults()", violation.message)

    def test_suite_userdefaults_check_allows_nil_non_code_and_production_files(self) -> None:
        self.write(
            "Tests/HeelerTests/CleanTests.swift",
            r'''// UserDefaults(suiteName: "comment")
/* outer /* inner */ UserDefaults.init(suiteName: "nested comment") */
let doc = "UserDefaults(suiteName: \"string\")"
let rawDoc = ##"Example: "UserDefaults(suiteName: "raw")""##
let multilineDoc = """
    UserDefaults.init(suiteName: "multiline")
    """
let rawMultilineDoc = #"""
    super.init(suiteName: "raw multiline")
    """#
let defaults = UserDefaults(suiteName: nil)
let explicitDefault = UserDefaults.init(suiteName: // no named suite
    nil /* still no named suite */)
let memory = InMemoryUserDefaults()
''',
        )
        self.write(
            "Packages/Demo/Tests/TestSupport/InMemoryUserDefaults.swift",
            "class InMemoryUserDefaults: UserDefaults { init() { super.init(suiteName: nil)! } }\n",
        )
        production = 'let defaults = UserDefaults(suiteName: "group.app")\n'
        self.write("Sources/Heeler/App.swift", production)
        self.write("Packages/Demo/Sources/Demo/AppGroup.swift", production)
        self.assertEqual(CHECKER.check_repository(self.root), [])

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
