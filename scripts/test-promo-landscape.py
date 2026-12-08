#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
import unittest

import numpy as np
from PIL import Image

SCRIPT = Path(__file__).with_name("promo-landscape.py")
SPEC = importlib.util.spec_from_file_location("promo_landscape", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
promo_landscape = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = promo_landscape
SPEC.loader.exec_module(promo_landscape)


class PromoLandscapeDropTests(unittest.TestCase):
    def test_drop_frame_pair_picks_adjacent_cut_frames(self):
        self.assertEqual(promo_landscape.drop_frame_pair(2.0, 3.5, 600, fps=60), (119, 210))
        self.assertEqual(promo_landscape.drop_frame_pair(0.0, 1.0, 600, fps=60), (0, 60))

    def test_drop_diff_pixels_counts_pixels_strictly_above_24_levels(self):
        base = np.full((16, 16, 3), 100, dtype=np.uint8)
        at_threshold = base.copy()
        at_threshold[0:5, 0:5, 0] = 124
        self.assertEqual(promo_landscape.drop_diff_pixels(base, at_threshold), 0)

        above_threshold = base.copy()
        above_threshold[0, 0:9, 2] = 125
        self.assertEqual(promo_landscape.drop_diff_pixels(base, above_threshold), 9)

        pil_before = Image.fromarray(base)
        pil_after = Image.fromarray(above_threshold)
        self.assertEqual(promo_landscape.drop_diff_pixels(pil_before, pil_after), 9)

    def test_check_drops_passes_when_under_ten_pixels_change(self):
        base = np.full((20, 20, 3), 80, dtype=np.uint8)
        slightly_changed = base.copy()
        slightly_changed[0, 0:9, 1] = 105
        frames = {59: base, 120: slightly_changed}
        errors = promo_landscape.check_drops(
            [(1.0, 2.0)],
            count=300,
            fetch_frame=lambda idx: frames[idx],
        )
        self.assertEqual(errors, [])

    def test_check_drops_fails_at_ten_or_more_changed_pixels(self):
        base = np.full((20, 20, 3), 80, dtype=np.uint8)
        settled = base.copy()
        settled[0, 0:10, 0] = 105
        frames = {59: base, 120: settled}
        errors = promo_landscape.check_drops(
            [(1.0, 2.0)],
            count=300,
            fetch_frame=lambda idx: frames[idx],
        )
        self.assertEqual(len(errors), 1)
        self.assertIn("10 pixels differ by >24 levels (limit <10)", errors[0])
        self.assertIn("frames 59 -> 120", errors[0])

    def test_check_drops_rejects_invalid_overlapping_and_out_of_bounds_ranges(self):
        base = np.zeros((4, 4, 3), dtype=np.uint8)
        errors = promo_landscape.check_drops(
            [(2.0, 1.5), (1.0, 3.0), (2.5, 4.0), (4.5, 6.0)],
            count=300,
            fetch_frame=lambda _idx: base,
        )
        self.assertEqual(len(errors), 3)
        self.assertTrue(any("invalid range" in msg for msg in errors))
        self.assertTrue(any("overlaps previous drop" in msg for msg in errors))
        self.assertTrue(any("outside clip" in msg for msg in errors))

    def test_check_drops_allows_empty_drops(self):
        self.assertEqual(
            promo_landscape.check_drops([], count=300, fetch_frame=lambda _idx: None),
            [],
        )


if __name__ == "__main__":
    unittest.main()
