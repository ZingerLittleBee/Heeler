#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import math
import re
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "output" / "app-store"))
from backdrop import backdrop  # noqa: E402

W, H = 1920, 1080
FPS = 60
SANS = "/System/Library/Fonts/SFNS.ttf"
MONO = "/System/Library/Fonts/SFNSMono.ttf"
SRGB = Path("/System/Library/ColorSync/Profiles/sRGB Profile.icc")
INK = (250, 250, 253)
SOFT = (198, 202, 214)
MUTED = (122, 127, 142)
GLASS = (3, 3, 4)
LEFT = 128
COLUMN = 880
CENTER_Y = 548
BODY = 50
DEVICE_X = 1436
DEVICE_FIT = 1000
DEVICE_EDGE = 48
LIGHT_CENTER = (DEVICE_X, 470)
LIGHT_RADII = (820, 640)
SETTLE = (0.955, 1.8)
ENTER_GAP = 0.34
EXIT = 0.3
LOUDNESS = -16.0
PEAK = -1.5
FADE_OUT = 2.0
DROP_DIFF_LEVEL = 24
DROP_MAX_DIFF_PIXELS = 10
SPEC_HELP = """spec (paths relative to the file; times in clip seconds unless noted):
  clip        the full-screen promo clip to frame
  scale       the clip's pixels per point (default 3)
  out, poster the landscape video and its poster
  poster_at   output seconds of the poster frame
  icon        the app icon (default landing/public/icon-512.png)
  brand       [name, version] for the corner lockup
  lead_in     output seconds on the clip's first frame before it plays
  length      output seconds in all; the clip's last frame holds to the end
  drops       [[start, end], ...] clip stretches left out; keep them inside still screens
  crf         x264 quality (default 16)
  cards      in order, each:
    in        when its text enters; the previous card's text leaves just before
    kicker    small label; cards with one are the steps of the progress bars
    title     lines; {braces} dim a part
    title_size
    body      one paragraph, wrapped; a newline forces a break; [[x]] draws x as a key
    end       true for the closing card: the icon above the title, lockup and bars hidden
    accent    [r, g, b] for the kicker, the bars and the light behind the device
    camera    zoom (1 shows the whole device), anchor (top, bottom or center), at, dur"""


def clamp(u: float) -> float:
    return min(max(u, 0.0), 1.0)


def ease_out(u: float) -> float:
    return 1 - (1 - clamp(u)) ** 4


def ease_in(u: float) -> float:
    return clamp(u) ** 3


def ease_in_out(u: float) -> float:
    u = clamp(u)
    return 8 * u ** 4 if u < 0.5 else 1 - (-2 * u + 2) ** 4 / 2


def sans(size: int, weight: int) -> ImageFont.FreeTypeFont:
    font = ImageFont.truetype(SANS, size)
    font.set_variation_by_axes([100, min(max(size, 17), 96), 400, weight])
    return font


def mono(size: int, name: str) -> ImageFont.FreeTypeFont:
    font = ImageFont.truetype(MONO, size)
    font.set_variation_by_name(name)
    return font


def stamp(sprite: np.ndarray, mask: Image.Image, color: tuple, opacity: float = 1.0) -> None:
    a = (np.asarray(mask, np.float32) / 255 * opacity)[..., None]
    sprite[..., :3] = np.array(color, np.float32) / 255 * a + sprite[..., :3] * (1 - a)
    sprite[..., 3:] = a + sprite[..., 3:] * (1 - a)


def blit(canvas: np.ndarray, sprite: np.ndarray, x: float, y: float, opacity: float = 1.0,
         clip: tuple | None = None) -> None:
    if opacity <= 0:
        return
    ix, iy = math.floor(x), math.floor(y)
    fx, fy = x - ix, y - iy
    if fx > 1e-3 or fy > 1e-3:
        h, w = sprite.shape[:2]
        moved = np.zeros((h + 1, w + 1, 4), np.float32)
        moved[:h, :w] += sprite * ((1 - fx) * (1 - fy))
        moved[:h, 1:] += sprite * (fx * (1 - fy))
        moved[1:, :w] += sprite * ((1 - fx) * fy)
        moved[1:, 1:] += sprite * (fx * fy)
        sprite = moved
    h, w = sprite.shape[:2]
    left, top, right, bottom = clip or (0, 0, W, H)
    x0, y0 = max(ix, left, 0), max(iy, top, 0)
    x1, y1 = min(ix + w, right, W), min(iy + h, bottom, H)
    if x0 >= x1 or y0 >= y1:
        return
    part = sprite[y0 - iy:y1 - iy, x0 - ix:x1 - ix]
    under = canvas[y0:y1, x0:x1].astype(np.float32)
    mixed = part[..., :3] * (255 * opacity) + under * (1 - part[..., 3:] * opacity)
    canvas[y0:y1, x0:x1] = np.clip(np.rint(mixed), 0, 255).astype(np.uint8)


class Line:
    pad = 18

    def __init__(self, width: float, font: ImageFont.FreeTypeFont) -> None:
        self.ascent, self.descent = font.getmetrics()
        self.width = width
        size = (math.ceil(width) + 2 * self.pad, self.ascent + self.descent + 2 * self.pad)
        self.sprite = np.zeros((size[1], size[0], 4), np.float32)
        self.cuts = [0, size[0]]

    def mask(self) -> tuple[Image.Image, ImageDraw.ImageDraw]:
        image = Image.new("L", (self.sprite.shape[1], self.sprite.shape[0]), 0)
        return image, ImageDraw.Draw(image)

    def pieces(self) -> list[tuple[int, int]]:
        return list(zip(self.cuts[:-1], self.cuts[1:], strict=True))


def title_line(text: str, font: ImageFont.FreeTypeFont, color: tuple, dim: tuple, tracking: float = 0.0,
               by_chars: bool = True) -> Line:
    runs, muted = [], False
    for part in re.split(r"([{}])", text):
        if part in ("{", "}"):
            muted = part == "{"
        elif part:
            runs.append((part, dim if muted else color))
    plain = "".join(run for run, _ in runs)
    starts = [font.getlength(plain[:i]) + tracking * i for i in range(len(plain) + 1)]
    line = Line(starts[-1] - tracking, font)
    base = line.pad + line.ascent
    offset = 0
    for run, ink in runs:
        image, draw = line.mask()
        if tracking:
            for i, char in enumerate(run):
                draw.text((line.pad + starts[offset + i], base), char, font=font, fill=255, anchor="ls")
        else:
            draw.text((line.pad + starts[offset], base), run, font=font, fill=255, anchor="ls")
        stamp(line.sprite, image, ink)
        offset += len(run)
    if by_chars:
        inner = [round(line.pad + starts[i]) for i in range(1, len(plain)) if plain[i] != " "]
        line.cuts = [0, *inner, line.sprite.shape[1]]
    return line


def body_lines(text: str, font: ImageFont.FreeTypeFont, color: tuple, accent: tuple, width: float) -> list[Line]:
    space = font.getlength(" ")
    key_font = mono(round(font.size * 0.8), "Bold")
    key_width = font.size * 0.92

    def advance(word: str) -> float:
        return key_width if word.startswith("[[") else font.getlength(word)

    def measure(words: list[str]) -> float:
        return sum(advance(word) for word in words) + space * (len(words) - 1)

    words = text.split()
    rows = [words]
    if measure(words) > width:
        splits = [(max(measure(words[:i]), measure(words[i:])), i) for i in range(1, len(words))
                  if measure(words[:i]) <= width and measure(words[i:]) <= width]
        if splits:
            cut = min(splits)[1]
            rows = [words[:cut], words[cut:]]
        else:
            rows, row = [], []
            for word in words:
                if row and measure(row + [word]) > width:
                    rows.append(row)
                    row = []
                row.append(word)
            rows.append(row)
    lines = []
    for row in rows:
        line = Line(measure(row), font)
        base = line.pad + line.ascent
        image, draw = line.mask()
        x, cuts = float(line.pad), []
        for word in row:
            if word.startswith("[["):
                top, bottom = base - font.size * 0.86, base + font.size * 0.14
                box = (x + 1, top, x + key_width - 1, bottom)
                fill, fill_draw = line.mask()
                fill_draw.rounded_rectangle(box, radius=font.size * 0.24, fill=255)
                stamp(line.sprite, fill, accent, 0.2)
                edge, edge_draw = line.mask()
                edge_draw.rounded_rectangle(box, radius=font.size * 0.24, outline=255, width=2)
                stamp(line.sprite, edge, accent, 0.9)
                glyph, glyph_draw = line.mask()
                glyph_draw.text((x + key_width / 2, (top + bottom) / 2), word[2:-2], font=key_font, fill=255,
                                anchor="mm")
                stamp(line.sprite, glyph, INK)
            else:
                draw.text((x, base), word, font=font, fill=255, anchor="ls")
            x += advance(word) + space
            cuts.append(round(x - space / 2))
        stamp(line.sprite, image, color)
        line.cuts = [0, *cuts[:-1], line.sprite.shape[1]]
        lines.append(line)
    return lines


def rounded(image: Image.Image, size: int) -> np.ndarray:
    factor = 4
    mask = Image.new("L", (size * factor, size * factor), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size * factor - 1, size * factor - 1),
                                           radius=size * factor * 0.225, fill=255)
    mask = mask.resize((size, size), Image.LANCZOS)
    rgb = np.asarray(image.convert("RGB").resize((size, size), Image.LANCZOS), np.float32) / 255
    alpha = np.asarray(mask, np.float32)[..., None] / 255
    return np.concatenate([rgb * alpha, alpha], axis=2)


class Device:
    def __init__(self, screen: tuple[int, int], scale: float) -> None:
        sw, sh = screen
        bezel, frame, depth = round(4.8 * scale), round(3 * scale), round(1.3 * scale)
        edge = bezel + frame
        self.margin = depth + 16
        self.body = (sw + 2 * edge, sh + 2 * edge)
        self.origin = (self.margin + edge, self.margin + edge)
        size = (self.body[0] + 2 * self.margin, self.body[1] + 2 * self.margin)
        radius = 62 * scale
        k = 2

        def box(inset: float) -> list[float]:
            return [(self.margin + inset) * k, (self.margin + inset) * k,
                    (self.margin + self.body[0] - inset) * k - 1, (self.margin + self.body[1] - inset) * k - 1]

        ramp = np.linspace(0, 1, size[1] * k)[:, None, None]
        tone = np.array((96, 98, 106)) * (1 - ramp) ** 2 + np.array((44, 46, 51)) * (1 - (1 - ramp) ** 2)
        metal = Image.fromarray(np.broadcast_to(tone, (size[1] * k, size[0] * k, 3)).astype(np.uint8))
        rgb = metal.copy()
        alpha = Image.new("L", rgb.size, 0)
        draw, alpha_draw = ImageDraw.Draw(rgb), ImageDraw.Draw(alpha)
        for side, start, end in ((-1, 0.165, 0.198), (-1, 0.238, 0.302), (-1, 0.322, 0.386), (1, 0.262, 0.372)):
            x0 = self.margin - depth if side < 0 else self.margin + self.body[0] - 3 * depth
            y0, y1 = self.margin + start * self.body[1], self.margin + end * self.body[1]
            button = [x0 * k, y0 * k, (x0 + 4 * depth) * k, y1 * k]
            draw.rounded_rectangle(button, radius=depth * k, fill=(58, 60, 66))
            alpha_draw.rounded_rectangle(button, radius=depth * k, fill=255)
        ring = Image.new("L", rgb.size, 0)
        ImageDraw.Draw(ring).rounded_rectangle(box(0), radius=(radius + edge) * k, fill=255)
        rgb.paste(metal, (0, 0), ring)
        alpha_draw.rounded_rectangle(box(0), radius=(radius + edge) * k, fill=255)
        draw.rounded_rectangle(box(frame * 0.42), radius=(radius + edge - frame * 0.42) * k,
                               outline=(30, 31, 35), width=round(frame * 0.2 * k))
        draw.rounded_rectangle(box(frame), radius=(radius + bezel) * k, fill=GLASS)
        self.rgb = rgb.resize(size, Image.LANCZOS)
        self.alpha = alpha.resize(size, Image.LANCZOS)
        screen_mask = Image.new("L", (sw * k, sh * k), 0)
        ImageDraw.Draw(screen_mask).rounded_rectangle((0, 0, sw * k - 1, sh * k - 1), radius=radius * k, fill=255)
        self.screen_mask = screen_mask.resize((sw, sh), Image.LANCZOS)
        self.shade = 8
        spread = 56
        small = self.alpha.resize((size[0] // self.shade, size[1] // self.shade), Image.BILINEAR)
        shadow = Image.new("L", (small.width + 2 * spread, small.height + 2 * spread), 0)
        shadow.paste(small, (spread, spread))
        self.shadow = shadow.filter(ImageFilter.GaussianBlur(17)).point(lambda value: round(value * 0.66))

    def draw(self, canvas: Image.Image, frame: Image.Image, zoom: float, top: float) -> None:
        height = DEVICE_FIT * zoom
        s = height / self.body[1]
        self.rgb.paste(GLASS, (*self.origin, self.origin[0] + frame.width, self.origin[1] + frame.height))
        self.rgb.paste(frame, self.origin, self.screen_mask)
        shadow_size = (round(self.shadow.width * self.shade * s), round(self.shadow.height * self.shade * s))
        canvas.paste((0, 0, 0), (round(DEVICE_X - shadow_size[0] / 2),
                                 round(top + height / 2 - shadow_size[1] / 2 + 0.03 * height)),
                     self.shadow.resize(shadow_size, Image.BILINEAR))
        x0, y0 = DEVICE_X - self.rgb.width * s / 2, top - self.margin * s
        ix0, iy0 = max(0, math.ceil(x0)), max(0, math.ceil(y0))
        ix1, iy1 = min(W, math.floor(x0 + self.rgb.width * s)), min(H, math.floor(y0 + self.rgb.height * s))
        source = ((ix0 - x0) / s, (iy0 - y0) / s, (ix1 - x0) / s, (iy1 - y0) / s)
        size = (ix1 - ix0, iy1 - iy0)
        canvas.paste(self.rgb.resize(size, Image.LANCZOS, box=source), (ix0, iy0),
                     self.alpha.resize(size, Image.LANCZOS, box=source))


class Block:
    def __init__(self, card: dict, icon: Image.Image, start: float, end: float | None) -> None:
        self.start, self.end = start, end
        self.items = []
        accent = tuple(card["accent"])
        size = card.get("title_size", 104)
        title_font, body_font = sans(size, 700), sans(BODY, 400)
        by_words = len(card.get("title", [])) > 1
        if by_words:
            titles = [body_lines(text, title_font, INK, accent, 10 * W)[0] for text in card["title"]]
        else:
            titles = [title_line(text, title_font, INK, MUTED) for text in card.get("title", [])]
        body = [line for part in card.get("body", "").split("\n") if part
                for line in body_lines(part, body_font, SOFT, accent, COLUMN)]
        kicker = title_line(card["kicker"], mono(26, "Medium"), accent, accent, 3.0, False) if "kicker" in card \
            else None
        icon_size = 116 if card.get("end") else 0
        pitch, body_pitch = size * 1.1, round(BODY * 1.38)
        total = ((icon_size + 40 if icon_size else 0) + (58 if kicker else 0) + pitch * len(titles)
                 + (26 + body_pitch * len(body) if body else 0))
        y = CENTER_Y - total / 2
        delay = 0.0
        if icon_size:
            self.items.append((rounded(icon, icon_size), [(0, icon_size)], LEFT, y, None, 0.0, 0.0, 22.0))
            y += icon_size + 40
            delay = 0.12
        if kicker:
            self.items.append((kicker.sprite, kicker.pieces(), LEFT - kicker.pad, y - kicker.pad, None, 0.0, 0.0,
                               14.0))
            y += 58
        delay += 0.08
        for line in titles:
            top = y + size * 0.86 - line.ascent - line.pad
            clip = (0, math.floor(y - size * 0.04), W, math.ceil(y + size * 1.13))
            stagger = 0.07 if by_words else 0.022
            self.items.append((line.sprite, line.pieces(), LEFT - line.pad, top, clip, delay, stagger, pitch))
            delay += stagger * len(line.pieces()) if by_words else 0.0
            y += pitch
        y += 26
        delay += 0.1 if by_words else 0.24
        for line in body:
            top = y + BODY - line.ascent - line.pad
            self.items.append((line.sprite, line.pieces(), LEFT - line.pad, top, None, delay, 0.035, 16.0))
            delay += 0.035 * len(line.pieces())
            y += body_pitch

    def draw(self, canvas: np.ndarray, t: float) -> None:
        if t < self.start:
            return
        leave = ease_in((t - self.end) / EXIT) if self.end is not None else 0.0
        if leave >= 1:
            return
        for sprite, pieces, x, y, clip, delay, stagger, rise in self.items:
            for index, (x0, x1) in enumerate(pieces):
                age = t - self.start - delay - index * stagger
                if age <= 0:
                    continue
                shown = ease_out(age / (0.75 if clip else 0.6))
                opacity = (clamp(age / 0.12) if clip else shown) * (1 - leave)
                blit(canvas, sprite[:, x0:x1], x + x0, y + (1 - shown) * rise - 28 * leave, opacity, clip)


def probe_clip(clip: str) -> tuple[tuple[int, int], int]:
    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-count_packets",
         "-show_entries", "stream=width,height,nb_read_packets", "-of", "csv=p=0", clip],
        capture_output=True, text=True, check=True,
    ).stdout.strip().split(",")
    return (int(probe[0]), int(probe[1])), int(probe[2])


def grab_frame(clip: str, size: tuple[int, int], clip_index: int, fps: int = FPS) -> Image.Image:
    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-ss", f"{max(clip_index / fps - 0.008, 0):.4f}", "-i", clip,
         "-frames:v", "1", "-vf", "scale=in_color_matrix=bt709:in_range=tv:out_range=pc,format=rgb24",
         "-f", "rawvideo", "-"], capture_output=True, check=True,
    ).stdout
    return Image.frombytes("RGB", size, raw)


def drop_frame_pair(start: float, end: float, count: int, fps: int = FPS) -> tuple[int, int]:
    before = max(0, min(int(round(start * fps)) - 1, count - 1))
    after = max(0, min(int(round(end * fps)), count - 1))
    return before, after


def drop_diff_pixels(
    before: Image.Image | np.ndarray,
    after: Image.Image | np.ndarray,
    level: int = DROP_DIFF_LEVEL,
) -> int:
    a = np.asarray(before, dtype=np.int16)
    b = np.asarray(after, dtype=np.int16)
    if a.shape != b.shape:
        raise ValueError(f"frame shapes differ: {a.shape} vs {b.shape}")
    diff = np.abs(a - b)
    if diff.ndim == 3:
        diff = diff.max(axis=-1)
    return int(np.count_nonzero(diff > level))


def check_drops(
    drops: list[tuple[float, float]],
    count: int,
    fetch_frame,
    fps: int = FPS,
    level: int = DROP_DIFF_LEVEL,
    max_pixels: int = DROP_MAX_DIFF_PIXELS,
) -> list[str]:
    errors: list[str] = []
    if not drops:
        return errors
    if count <= 0:
        return ["clip has no frames"]
    prev_end: float | None = None
    for start, end in sorted(drops):
        if start < 0 or end <= start:
            errors.append(f"drop [{start:.3f}, {end:.3f}]: invalid range (require 0 <= start < end)")
            continue
        if prev_end is not None and start < prev_end:
            errors.append(f"drop [{start:.3f}, {end:.3f}]: overlaps previous drop ending at {prev_end:.3f}")
            continue
        if int(round(end * fps)) >= count:
            errors.append(
                f"drop [{start:.3f}, {end:.3f}]: end frame {int(round(end * fps))} is outside clip ({count} frames)"
            )
            continue
        prev_end = end
        before_idx, after_idx = drop_frame_pair(start, end, count, fps=fps)
        changed = drop_diff_pixels(fetch_frame(before_idx), fetch_frame(after_idx), level=level)
        if changed >= max_pixels:
            errors.append(
                f"drop [{start:.3f}, {end:.3f}] (frames {before_idx} -> {after_idx}): "
                f"{changed} pixels differ by >{level} levels (limit <{max_pixels}); move drop to a later still"
            )
    return errors


class Composition:
    def __init__(self, path: str) -> None:
        file = Path(path).resolve()
        spec = json.loads(file.read_text())
        for key in ("clip", "out", "poster", "icon"):
            if key in spec:
                spec[key] = str((file.parent / spec[key]).resolve())
        self.spec = spec
        self.clip = spec["clip"]
        self.size, self.count = probe_clip(self.clip)
        self.lead = spec.get("lead_in", 0.0)
        self.drops = sorted(tuple(drop) for drop in spec.get("drops", []))
        self.frames = round(spec["length"] * FPS)
        self.device = Device(self.size, spec.get("scale", 3))
        icon = Image.open(spec.get("icon", ROOT / "landing" / "public" / "icon-512.png"))
        cards = spec["cards"]
        starts = [self.out(card["in"]) for card in cards]
        self.blocks = [Block(card, icon, start, starts[i + 1] - ENTER_GAP if i + 1 < len(cards) else None)
                       for i, (card, start) in enumerate(zip(cards, starts, strict=True))]
        self.fields = [(start, backdrop((W, H), light=(tuple(card["accent"]), LIGHT_CENTER, LIGHT_RADII))
                        .convert("RGB")) for card, start in zip(cards, starts, strict=True)]
        self.moves = []
        for card in cards:
            view = card.get("camera")
            if view is None:
                continue
            top = {"top": DEVICE_EDGE, "bottom": H - DEVICE_EDGE - DEVICE_FIT * view["zoom"],
                   "center": (H - DEVICE_FIT * view["zoom"]) / 2}[view["anchor"]]
            if not self.moves:
                first = view["zoom"] * SETTLE[0]
                self.initial = (first, top + DEVICE_FIT * (view["zoom"] - first) / 2)
                self.moves.append((0.0, SETTLE[1], view["zoom"], top, ease_out))
            else:
                self.moves.append((self.out(view.get("at", card["in"])), view.get("dur", 0.9), view["zoom"], top,
                                   ease_in_out))
        self.steps = [(start, block.end, tuple(card["accent"]))
                      for card, start, block in zip(cards, starts, self.blocks, strict=True) if "kicker" in card]
        self.closing = next((start for card, start in zip(cards, starts, strict=True) if card.get("end")), None)
        name, version = spec.get("brand", ["Heeler", ""])
        name_line = title_line(name, sans(32, 600), INK, MUTED, by_chars=False)
        version_line = title_line(version, mono(23, "Regular"), MUTED, MUTED, by_chars=False)
        self.lockup = [(rounded(icon, 52), LEFT, 72),
                       (name_line.sprite, LEFT + 68 - name_line.pad, 72 + 37 - name_line.ascent - name_line.pad),
                       (version_line.sprite, LEFT + 68 + name_line.width + 14 - version_line.pad,
                        72 + 37 - version_line.ascent - version_line.pad)]
        bar = Image.new("L", (84 * 4, 6 * 4), 0)
        ImageDraw.Draw(bar).rounded_rectangle((0, 0, 84 * 4 - 1, 6 * 4 - 1), radius=12, fill=255)
        self.bar = bar.resize((84, 6), Image.LANCZOS)

    def out(self, clip_time: float) -> float:
        return self.lead + clip_time - sum(min(max(clip_time - a, 0.0), b - a) for a, b in self.drops)

    def clip_frame(self, index: int) -> int:
        at = index / FPS - self.lead
        if at <= 0:
            return 0
        for a, b in self.drops:
            if at >= a:
                at += b - a
        return min(int(round(at * FPS)), self.count - 1)

    def camera(self, t: float) -> tuple[float, float]:
        zoom, top = self.initial
        for start, duration, target_zoom, target_top, ease in self.moves:
            if t <= start:
                break
            u = ease((t - start) / duration)
            zoom, top = zoom + (target_zoom - zoom) * u, top + (target_top - top) * u
        return zoom, top

    def field(self, t: float) -> Image.Image:
        current = max((i for i, (start, _) in enumerate(self.fields) if t >= start - 0.45), default=0)
        mix = clamp((t - (self.fields[current][0] - 0.45)) / 0.9) if current else 1.0
        if mix >= 1:
            return self.fields[current][1].copy()
        return Image.blend(self.fields[current - 1][1], self.fields[current][1], ease_in_out(mix))

    def frame(self, index: int, screen: Image.Image) -> np.ndarray:
        t = index / FPS
        image = self.field(t)
        self.device.draw(image, screen, *self.camera(t))
        canvas = np.array(image)
        closing = clamp((t - (self.closing - ENTER_GAP)) / EXIT) if self.closing is not None else 0.0
        for sprite, x, y in self.lockup:
            blit(canvas, sprite, x, y, 1 - closing)
        if self.steps:
            shown = clamp((t - self.steps[0][0]) / 0.5) * (1 - closing)
            for i, (start, end, accent) in enumerate(self.steps):
                x = LEFT + i * 94
                track = np.zeros((6, 84, 4), np.float32)
                stamp(track, self.bar, INK, 0.16)
                blit(canvas, track, x, 968, shown)
                done = clamp((t - start) / ((end or self.frames / FPS) - start))
                if done > 0:
                    fill = np.zeros((6, 84, 4), np.float32)
                    stamp(fill, self.bar, accent if done < 1 else SOFT, 1.0 if done < 1 else 0.6)
                    width = done * 84
                    blit(canvas, fill[:, :math.floor(width)], x, 968, shown)
                    if width < 84:
                        blit(canvas, fill[:, math.floor(width):math.floor(width) + 1], x + math.floor(width), 968,
                             shown * (width - math.floor(width)))
        for block in self.blocks:
            block.draw(canvas, t)
        return canvas

    def grab(self, clip_index: int) -> Image.Image:
        return grab_frame(self.clip, self.size, clip_index)

    def check_drops(
        self,
        level: int = DROP_DIFF_LEVEL,
        max_pixels: int = DROP_MAX_DIFF_PIXELS,
    ) -> list[str]:
        return check_drops(self.drops, self.count, self.grab, fps=FPS, level=level, max_pixels=max_pixels)


def check_spec_drops(
    path: str,
    level: int = DROP_DIFF_LEVEL,
    max_pixels: int = DROP_MAX_DIFF_PIXELS,
) -> tuple[int, list[str]]:
    file = Path(path).resolve()
    spec = json.loads(file.read_text())
    clip = str((file.parent / spec["clip"]).resolve())
    drops = sorted(tuple(drop) for drop in spec.get("drops", []))
    if not drops:
        return 0, []
    size, count = probe_clip(clip)
    errors = check_drops(
        drops,
        count,
        lambda index: grab_frame(clip, size, index),
        fps=FPS,
        level=level,
        max_pixels=max_pixels,
    )
    return len(drops), errors


def check_cmd(args: argparse.Namespace) -> None:
    count, errors = check_spec_drops(args.spec, level=args.level, max_pixels=args.max_pixels)
    if errors:
        sys.exit("\n".join(errors))
    print(
        f"OK: {count} drop(s) passed (<{args.max_pixels} pixels differing by >{args.level} levels)",
        file=sys.stderr,
    )


def render(args: argparse.Namespace) -> None:
    comp = Composition(args.spec)
    if not getattr(args, "allow_drop_diff", False):
        errors = comp.check_drops()
        if errors:
            sys.exit("\n".join(errors))
    spec = comp.spec
    width, height = comp.size
    decode = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-i", comp.clip, "-vf",
         f"fps={FPS},scale=in_color_matrix=bt709:in_range=tv:out_range=pc,format=rgb24", "-f", "rawvideo", "-"],
        stdout=subprocess.PIPE)
    encode = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS),
         "-i", "-", "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,"
         "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv",
         "-c:v", "libx264", "-preset", "slow", "-crf", str(spec.get("crf", 16)), "-profile:v", "high",
         "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
         "-an", "-movflags", "+faststart", spec["out"]], stdin=subprocess.PIPE)
    poster_index = round(spec.get("poster_at", 0.0) * FPS)
    current, at = None, -1
    for index in range(comp.frames):
        want = comp.clip_frame(index)
        while at < want:
            buffer = decode.stdout.read(width * height * 3)
            if len(buffer) < width * height * 3:
                break
            current, at = buffer, at + 1
        pixels = comp.frame(index, Image.frombytes("RGB", comp.size, current))
        if index == poster_index and "poster" in spec:
            Image.fromarray(pixels).save(spec["poster"], icc_profile=SRGB.read_bytes())
        encode.stdin.write(pixels.tobytes())
        if index % 120 == 0:
            print(f"{index / FPS:5.1f} s of {comp.frames / FPS:.1f}", file=sys.stderr)
    encode.stdin.close()
    encode.wait()
    decode.kill()
    print(f"Wrote {comp.frames} frames ({comp.frames / FPS:.2f} s) to {spec['out']}", file=sys.stderr)


def sheet(args: argparse.Namespace) -> None:
    comp = Composition(args.spec)
    times = [float(value) for value in args.times]
    columns = min(args.columns, len(times))
    tw = args.width
    th = round(tw * H / W)
    label = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", max(14, tw // 36))
    rows = -(-len(times) // columns)
    contact = Image.new("RGB", (columns * tw + (columns + 1) * 8, rows * (th + 8) + 8), (60, 60, 60))
    draw = ImageDraw.Draw(contact)
    for i, t in enumerate(times):
        index = round(t * FPS)
        pixels = comp.frame(index, comp.grab(comp.clip_frame(index)))
        x, y = 8 + (i % columns) * (tw + 8), 8 + (i // columns) * (th + 8)
        contact.paste(Image.fromarray(pixels).resize((tw, th), Image.LANCZOS), (x, y))
        draw.text((x + 8, y + th - label.size - 10), f"{t:.2f}s", font=label, fill=(255, 214, 0))
    contact.save(args.out)
    print(f"Wrote {args.out} {contact.size}", file=sys.stderr)


def music(args: argparse.Namespace) -> None:
    def seconds(path: str) -> float:
        return float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of",
                                     "csv=p=0", path], capture_output=True, text=True, check=True).stdout)

    length = seconds(args.video)
    if seconds(args.track) < args.start + length:
        sys.exit(f"{args.track} ends before the video does: start earlier or pick a longer track")
    chain = (f"atrim=start={args.start}:duration={length:.3f},asetpts=PTS-STARTPTS,aresample=48000,"
             f"aformat=channel_layouts=stereo,afade=t=in:st=0:d=0.02,"
             f"afade=t=out:st={length - FADE_OUT:.3f}:d={FADE_OUT}")

    def measure(gain: float) -> tuple[float, float]:
        log = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", args.track, "-af",
                              f"{chain},volume={gain:.2f}dB,ebur128=peak=true", "-f", "null", "-"],
                             capture_output=True, text=True, check=True).stderr
        summary = log[log.rfind("Summary"):]
        return (float(re.search(r"I:\s*(-?[\d.]+) LUFS", summary).group(1)),
                float(re.search(r"Peak:\s*(-?[\d.]+) dBFS", summary).group(1)))

    loud, peak = measure(0.0)
    gain = min(LOUDNESS - loud, PEAK - peak)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", args.video, "-i", args.track, "-filter_complex",
                    f"[1:a]{chain},volume={gain:.2f}dB[a]", "-map", "0:v", "-map", "[a]", "-c:v", "copy",
                    "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", "-t", f"{length:.3f}", args.out],
                   check=True)
    mixed, mixed_peak = measure(gain)
    rate = 8000
    samples = np.frombuffer(subprocess.run(["ffmpeg", "-v", "error", "-i", args.out, "-ac", "1", "-ar", str(rate),
                                            "-f", "f32le", "-"], capture_output=True, check=True).stdout,
                            np.float32)
    levels = [20 * math.log10(max(float(np.sqrt(np.mean(samples[i:i + 2 * rate] ** 2))), 1e-6))
              for i in range(0, len(samples) - rate, 2 * rate)]
    print(f"{Path(args.out).name}: {length:.2f} s, track {args.start:.2f} to {args.start + length:.2f} s, "
          f"{loud:.1f} LUFS peak {peak:.1f} dBFS, gain {gain:+.2f} dB, now {mixed:.1f} LUFS peak {mixed_peak:.1f}",
          file=sys.stderr)
    print("level every 2 s (dB): " + " ".join(f"{level:.0f}" for level in levels), file=sys.stderr)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Frame a full-screen promo clip for landscape posts: the clip plays inside a drawn device on "
                    "one side of a 1920x1080 field, with titles beside it that change card by card while the "
                    "view moves over the device. `music` puts a track under any finished clip.",
        epilog=SPEC_HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    rendering = commands.add_parser("render", help="compose and encode the whole video (no audio)",
                                    epilog=SPEC_HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    rendering.add_argument("spec")
    rendering.add_argument(
        "--allow-drop-diff",
        action="store_true",
        help="skip the drop-cut pixel difference check before rendering",
    )
    checking = commands.add_parser(
        "check",
        help=f"verify each drop joins matching frames (<{DROP_MAX_DIFF_PIXELS} pixels >{DROP_DIFF_LEVEL} levels apart)",
    )
    checking.add_argument("spec")
    checking.add_argument("--level", type=int, default=DROP_DIFF_LEVEL)
    checking.add_argument("--max-pixels", type=int, default=DROP_MAX_DIFF_PIXELS)
    sheeting = commands.add_parser("sheet", help="compose the frames at the given output seconds into one image")
    sheeting.add_argument("spec")
    sheeting.add_argument("out")
    sheeting.add_argument("times", nargs="+")
    sheeting.add_argument("--columns", type=int, default=3)
    sheeting.add_argument("--width", type=int, default=960)
    mixing = commands.add_parser("music", help="copy a finished video and put a track under it, levelled to "
                                 f"about {LOUDNESS:.0f} LUFS below a {PEAK} dBFS peak and faded out over the "
                                 f"last {FADE_OUT:.0f} s; prints the level every 2 s")
    mixing.add_argument("video")
    mixing.add_argument("track")
    mixing.add_argument("out")
    mixing.add_argument("--start", type=float, default=0.0, help="seconds into the track where the excerpt begins")
    args = parser.parse_args()
    {"render": render, "check": check_cmd, "sheet": sheet, "music": music}[args.command](args)


if __name__ == "__main__":
    main()
