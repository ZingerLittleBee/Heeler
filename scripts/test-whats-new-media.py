#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
import io
from pathlib import Path
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("whats-new-media.py")
SPEC = importlib.util.spec_from_file_location("whats_new_media", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
whats_new_media = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = whats_new_media
SPEC.loader.exec_module(whats_new_media)

SAMPLE_SWIFT = """
package struct WhatsNewHighlight {
    package static var catalog: [WhatsNewHighlight] {
        [
            WhatsNewHighlight(
                id: "0.1.26.demo-clip",
                media: .video("demo-clip")
            ),
            WhatsNewHighlight(
                id: "0.1.26.demo-still",
                media: .image("demo-still")
            ),
        ]
    }
}
"""


class WhatsNewMediaCatalogTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="heeler-whats-new-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.catalog = self.root / whats_new_media.DEFAULT_CATALOG
        self.media_dir = self.root / whats_new_media.DEFAULT_MEDIA_DIR
        self.catalog.parent.mkdir(parents=True)
        self.media_dir.mkdir(parents=True)

    def write_fixture(self, swift_text: str = SAMPLE_SWIFT, files: dict[str, int] | None = None) -> None:
        self.catalog.write_text(swift_text, encoding="utf-8")
        assets = files if files is not None else {
            "demo-clip.mp4": 100_000,
            "demo-clip-poster.webp": 40_000,
            "demo-still.webp": 80_000,
        }
        for name, size in assets.items():
            (self.media_dir / name).write_bytes(b"x" * size)

    def test_committed_catalog_passes(self):
        out = io.StringIO()
        failures = whats_new_media.check_catalog(root=whats_new_media.ROOT, out=out)
        self.assertEqual(failures, 0, out.getvalue())
        self.assertIn("WhatsNew media OK:", out.getvalue())

    def test_parse_catalog_media_ignores_comments_and_outside_declarations(self):
        swift = """
        let ignored = WhatsNewHighlight(media: .image("outside"))
        package struct WhatsNewHighlight {
            package static var catalog: [WhatsNewHighlight] {
                // media: .video("commented-out")
                /* media: .image("block-commented") */
                [
                    WhatsNewHighlight(media: .video("clip-one")),
                    WhatsNewHighlight(media: .image("still-one")),
                ]
            }
        }
        """
        self.assertEqual(
            whats_new_media.parse_catalog_media(swift),
            [("video", "clip-one"), ("image", "still-one")],
        )

    def test_valid_catalog_and_budget_pass(self):
        self.write_fixture()
        out = io.StringIO()
        failures = whats_new_media.check_catalog(root=self.root, out=out)
        self.assertEqual(failures, 0, out.getvalue())

    def test_missing_video_or_poster_or_image_fails(self):
        self.write_fixture(files={"demo-clip.mp4": 50_000})
        out = io.StringIO()
        failures = whats_new_media.check_catalog(root=self.root, out=out)
        self.assertEqual(failures, 2, out.getvalue())
        self.assertIn("demo-clip-poster.webp", out.getvalue())
        self.assertIn("demo-still.webp", out.getvalue())

    def test_orphaned_asset_fails(self):
        self.write_fixture(
            files={
                "demo-clip.mp4": 50_000,
                "demo-clip-poster.webp": 20_000,
                "demo-still.webp": 30_000,
                "leftover.mp4": 10_000,
            }
        )
        out = io.StringIO()
        failures = whats_new_media.check_catalog(root=self.root, out=out)
        self.assertEqual(failures, 1, out.getvalue())
        self.assertIn("orphaned media asset", out.getvalue())
        self.assertIn("leftover.mp4", out.getvalue())

    def test_oversized_and_empty_assets_fail_budget(self):
        self.write_fixture(
            files={
                "demo-clip.mp4": whats_new_media.MAX_ASSET_BYTES + 1,
                "demo-clip-poster.webp": 0,
                "demo-still.webp": whats_new_media.MAX_ASSET_BYTES,
            }
        )
        out = io.StringIO()
        failures = whats_new_media.check_catalog(root=self.root, out=out)
        self.assertEqual(failures, 2, out.getvalue())
        self.assertIn("demo-clip.mp4", out.getvalue())
        self.assertIn("exceeds", out.getvalue())
        self.assertIn("demo-clip-poster.webp", out.getvalue())
        self.assertIn("empty", out.getvalue())

    def test_duplicate_slug_fails(self):
        swift = """
        package struct WhatsNewHighlight {
            package static var catalog: [WhatsNewHighlight] {
                [
                    WhatsNewHighlight(media: .image("dup")),
                    WhatsNewHighlight(media: .image("dup")),
                ]
            }
        }
        """
        self.write_fixture(swift_text=swift, files={"dup.webp": 1024})
        out = io.StringIO()
        failures = whats_new_media.check_catalog(root=self.root, out=out)
        self.assertEqual(failures, 1, out.getvalue())
        self.assertIn("duplicate catalog media slug", out.getvalue())


if __name__ == "__main__":
    unittest.main()
