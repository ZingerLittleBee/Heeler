#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

try:
    import numpy as np
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    np = None
    Image = None
    ImageDraw = None
    ImageFont = None

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CATALOG = Path("Packages/HeelerKit/Sources/HeelerCore/WhatsNew/WhatsNewHighlight.swift")
DEFAULT_MEDIA_DIR = Path("Sources/Heeler/Resources/WhatsNew")
MAX_ASSET_BYTES = 400 * 1024
CATALOG_DECL_RE = re.compile(r"\bstatic\s+var\s+catalog\s*:\s*\[WhatsNewHighlight\]\s*\{")
CATALOG_MEDIA_RE = re.compile(r'\bmedia\s*:\s*\.(video|image)\(\s*"([^"]+)"\s*\)')
SRGB = Path("/System/Library/ColorSync/Profiles/sRGB Profile.icc")
OW, OH = 1024, 768
FPS = 30
PAN = 0.4
PROMO_FPS = 60
TAP_LIFE = 0.38
TAP_POINTS = 16
TAP_RING_POINTS = 1.3
EDIT_HELP = """edit list for clip (paths relative to the file):
  raw          the recording from `record`
  rec_start    epoch seconds of "Recording started"; default: the raw file's .start sidecar
  taps         the driver's taps.log
  tap_offset   seconds added to a tap's start to place its marker (default 0.1)
  scale        screen pixels per point (default 3)
  segments     [[raw_start, raw_end], ...] kept in order
  y0           first band top, in raw pixels
  pans         [[out_time, band_top, seconds?], ...] eased pans (default 0.4 s)
  crossfade    seconds blended into the first frame at the end (default 0.4)
  poster_t     output time of the poster frame
  crf          x265 quality (default 33)
  out, poster  the clip and its poster
  labels       [[out_time, caption], ...] frames for `sheet`"""
PROMO_HELP = """edit list for promo (paths relative to the file):
  raw, rec_start, taps, tap_offset, scale, poster_t, labels   as for clip
  segments     [[raw_start, raw_end, speed?], ...] kept in order; speed defaults to 1
  hold         seconds the last frame stays on screen at the end (default 0)
  crf          x264 quality (default 16)
  out, poster  the clip and its poster"""


def check_asset_budget(path: Path, max_bytes: int = MAX_ASSET_BYTES) -> str | None:
    if not path.exists():
        return f"{path.name}: file does not exist"
    size = path.stat().st_size
    if size == 0:
        return f"{path.name}: file is empty (0 bytes)"
    if size > max_bytes:
        return (
            f"{path.name}: {size} bytes ({size / 1024:.1f} KB) exceeds "
            f"{max_bytes} bytes ({max_bytes // 1024} KB) budget"
        )
    return None


def extract_catalog_block(swift_text: str) -> str:
    match = CATALOG_DECL_RE.search(swift_text)
    if match is None:
        raise ValueError("WhatsNewHighlight.catalog declaration not found")
    start = match.end()
    depth = 1
    i = start
    length = len(swift_text)
    in_string = False
    in_line_comment = False
    block_comment_depth = 0
    chunks: list[str] = []
    while i < length:
        ch = swift_text[i]
        nxt = swift_text[i + 1] if i + 1 < length else ""
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                chunks.append("\n")
            i += 1
            continue
        if block_comment_depth:
            if ch == "/" and nxt == "*":
                block_comment_depth += 1
                i += 2
                continue
            if ch == "*" and nxt == "/":
                block_comment_depth -= 1
                chunks.append(" ")
                i += 2
                continue
            i += 1
            continue
        if in_string:
            if ch == "\\" and i + 1 < length:
                chunks.append(swift_text[i:i + 2])
                i += 2
                continue
            if ch == '"':
                in_string = False
            chunks.append(ch)
            i += 1
            continue
        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
            continue
        if ch == "/" and nxt == "*":
            block_comment_depth = 1
            i += 2
            continue
        if ch == '"':
            in_string = True
            chunks.append(ch)
            i += 1
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return "".join(chunks)
        chunks.append(ch)
        i += 1
    raise ValueError("unterminated WhatsNewHighlight.catalog block")


def parse_catalog_media(swift_text: str) -> list[tuple[str, str]]:
    block = extract_catalog_block(swift_text)
    return [(match.group(1), match.group(2)) for match in CATALOG_MEDIA_RE.finditer(block)]


def expected_media_files(entries: list[tuple[str, str]]) -> dict[str, tuple[str, str]]:
    expected: dict[str, tuple[str, str]] = {}
    for kind, slug in entries:
        if kind == "video":
            expected[f"{slug}.mp4"] = (kind, slug)
            expected[f"{slug}-poster.webp"] = (kind, slug)
        elif kind == "image":
            expected[f"{slug}.webp"] = (kind, slug)
        else:
            raise ValueError(f"unsupported media kind: {kind!r}")
    return expected


def check_catalog(
    root: Path = ROOT,
    catalog_path: Path | None = None,
    media_dir: Path | None = None,
    max_bytes: int = MAX_ASSET_BYTES,
    out=sys.stdout,
) -> int:
    catalog_file = catalog_path if catalog_path is not None else root / DEFAULT_CATALOG
    assets_dir = media_dir if media_dir is not None else root / DEFAULT_MEDIA_DIR
    errors: list[str] = []

    if not catalog_file.exists():
        print(f"error: catalog file not found: {catalog_file}", file=out)
        return 1
    if not assets_dir.is_dir():
        print(f"error: media directory not found: {assets_dir}", file=out)
        return 1

    try:
        entries = parse_catalog_media(catalog_file.read_text(encoding="utf-8"))
    except ValueError as exc:
        print(f"error: {exc}", file=out)
        return 1

    if not entries:
        errors.append(f"{catalog_file}: no media entries found in WhatsNewHighlight.catalog")

    seen_slugs: set[str] = set()
    for _kind, slug in entries:
        if slug in seen_slugs:
            errors.append(f"duplicate catalog media slug: {slug!r}")
        seen_slugs.add(slug)

    expected = expected_media_files(entries)
    actual_files = {
        path.name: path
        for path in sorted(assets_dir.iterdir())
        if path.is_file() and path.name != ".DS_Store"
    }

    for filename in sorted(expected):
        if filename not in actual_files:
            kind, slug = expected[filename]
            errors.append(f"missing {kind} asset for slug {slug!r}: {filename}")

    for filename in sorted(actual_files):
        if filename not in expected:
            errors.append(f"orphaned media asset not referenced by catalog: {filename}")

    for filename in sorted(actual_files):
        budget_error = check_asset_budget(actual_files[filename], max_bytes=max_bytes)
        if budget_error is not None:
            errors.append(budget_error)

    for error in errors:
        print(f"error: {error}", file=out)
    if not errors:
        print(
            f"WhatsNew media OK: {len(entries)} catalog entries, {len(actual_files)} files, "
            f"all <= {max_bytes // 1024} KB",
            file=out,
        )
    return len(errors)


def save_image(image: Image.Image, path: str, icc: bytes) -> None:
    target = Path(path)
    if target.suffix.lower() != ".webp":
        image.save(target, icc_profile=icc)
        return
    cwebp = shutil.which("cwebp")
    if cwebp is not None:
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tmp:
            tmp_path = Path(tmp.name)
        try:
            image.save(tmp_path, format="PNG", icc_profile=icc)
            subprocess.run([cwebp, "-quiet", "-lossless", "-z", "9", "-metadata", "icc",
                            str(tmp_path), "-o", str(target)], check=True)
        finally:
            tmp_path.unlink(missing_ok=True)
    else:
        image.save(target, format="WEBP", lossless=True, quality=100, method=6, icc_profile=icc)


def ease(u: float) -> float:
    u = min(max(u, 0.0), 1.0)
    return u * u * (3 - 2 * u)


def band_top(t: float, y0: float, pans: list, s: float, sh: int) -> int:
    y = y0
    for pan in pans:
        start, target = pan[0], pan[1]
        duration = pan[2] if len(pan) > 2 else PAN
        if t < start:
            break
        y = y + (target - y) * ease((t - start) / duration)
    return int(round(min(max(y * s, 0), sh - OH)))


def load_edit(path: str) -> dict:
    file = Path(path).resolve()
    edit = json.loads(file.read_text())
    for key in ("raw", "taps", "out", "poster"):
        if key in edit:
            edit[key] = str((file.parent / edit[key]).resolve())
    if "rec_start" not in edit:
        edit["rec_start"] = float(Path(edit["raw"] + ".start").read_text())
    return edit


def frame_size(path: str) -> tuple[int, int]:
    probe = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                            "stream=width,height", "-of", "csv=p=0", path], capture_output=True, text=True, check=True)
    width, height = probe.stdout.strip().split(",")
    return int(width), int(height)


def tap_marks(edit: dict, to_out, factor: float) -> list[tuple[float, float, float]]:
    marks = []
    for line in Path(edit["taps"]).read_text().splitlines():
        kind, x, y, t0, _ = line.split()
        if kind not in ("tap", "press"):
            continue
        raw_t = float(t0) - edit["rec_start"] + edit.get("tap_offset", 0.1)
        at = to_out(raw_t)
        if at is None:
            continue
        marks.append((at, float(x) * factor, float(y) * factor))
        print(f"{kind} ({x}, {y}) raw {raw_t:.2f} s -> {at:.2f} s", file=sys.stderr)
    return marks


def mark_taps(image: Image.Image, marks: list, t: float, factor: float, top: int = 0) -> Image.Image:
    active = [(t - at, x, y - top) for at, x, y in marks if -0.04 <= t - at <= TAP_LIFE]
    if not active:
        return image.convert("RGB")
    overlay = Image.new("RGBA", image.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    radius = TAP_POINTS * factor
    for age, x, y in active:
        fade = 1.0 if age < 0.12 else 1.0 - (age - 0.12) / (TAP_LIFE - 0.12)
        r = radius * (1.0 + 0.25 * max(age, 0) / TAP_LIFE)
        draw.ellipse([x - r, y - r, x + r, y + r], fill=(255, 255, 255, int(110 * fade)),
                     outline=(255, 255, 255, int(200 * fade)), width=round(TAP_RING_POINTS * factor))
    return Image.alpha_composite(image.convert("RGBA"), overlay).convert("RGB")


def record(args: argparse.Namespace) -> None:
    out = Path(args.out).resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    sidecar = Path(str(out) + ".start")
    sidecar.unlink(missing_ok=True)
    child = subprocess.Popen(
        ["xcrun", "simctl", "io", args.udid, "recordVideo", "--codec=h264", "--force", str(out)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))

    def finish(*_: object) -> None:
        if child.poll() is None:
            child.send_signal(signal.SIGINT)

    signal.signal(signal.SIGINT, finish)
    signal.signal(signal.SIGTERM, finish)
    for line in child.stdout:
        sys.stderr.write(line)
        if "Recording started" in line and not sidecar.exists():
            sidecar.write_text(f"{time.time():.3f}\n")
    child.wait()
    print(f"Recorded {out}" if sidecar.exists() else f"Recording failed: {out}", file=sys.stderr)


def clip(args: argparse.Namespace) -> None:
    edit = load_edit(args.edit)
    width, height = frame_size(edit["raw"])
    sw, sh = OW, round(height * OW / width)
    s = sw / width
    factor = edit.get("scale", 3) * s
    segments = edit["segments"]
    out_starts, total = [], 0.0
    for start, end in segments:
        out_starts.append(total)
        total += end - start

    def to_out(raw_t: float) -> float | None:
        for (start, end), out_start in zip(segments, out_starts, strict=True):
            if start <= raw_t <= end:
                return out_start + raw_t - start
        return None

    marks = tap_marks(edit, to_out, factor)

    decode = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-fflags", "+igndts", "-i", edit["raw"], "-vf",
         f"setpts=PTS-STARTPTS,fps={FPS},scale={sw}:{sh}:flags=lanczos:in_color_matrix=bt709:in_range=tv:"
         "out_range=pc,format=rgb24", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
    encode = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{OW}x{OH}",
         "-r", str(FPS), "-i", "-", "-vf",
         "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=color_primaries=bt709:"
         "color_trc=iec61966-2-1:colorspace=bt709:range=tv",
         "-c:v", "libx265", "-preset", "slower", "-crf", str(edit.get("crf", 33)),
         "-x265-params", "log-level=error:keyint=600:min-keyint=60:bframes=8:ref=6:rc-lookahead=60:me=umh:merange=192",
         "-tag:v", "hvc1", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "iec61966-2-1",
         "-color_range", "tv", "-an", "-movflags", "+faststart+write_colr", edit["out"]], stdin=subprocess.PIPE)

    frame_bytes = sw * sh * 3
    count = int(round(total * FPS))
    fade_frames = int(round(edit.get("crossfade", 0.4) * FPS))
    poster_index = int(round(edit.get("poster_t", 1.0) * FPS))
    icc = SRGB.read_bytes()
    first = None
    written = index = segment = 0
    while written < count:
        buffer = decode.stdout.read(frame_bytes)
        if len(buffer) < frame_bytes:
            break
        raw_t = index / FPS
        index += 1
        while segment < len(segments) and raw_t > segments[segment][1]:
            segment += 1
        if segment >= len(segments):
            break
        start, _ = segments[segment]
        if raw_t < start:
            continue
        t = out_starts[segment] + raw_t - start
        frame = np.frombuffer(buffer, np.uint8).reshape(sh, sw, 3)
        top = band_top(t, edit["y0"], edit.get("pans", []), s, sh)
        pixels = np.asarray(mark_taps(Image.fromarray(frame[top:top + OH]), marks, t, factor, top))
        if first is None:
            first = pixels.copy()
        left = count - written
        if fade_frames and left <= fade_frames:
            a = ease(1.0 - (left - 1) / fade_frames)
            pixels = (pixels.astype(np.float32) * (1 - a) + first.astype(np.float32) * a).round().astype(np.uint8)
        if written == poster_index:
            save_image(Image.fromarray(pixels), edit["poster"], icc)
        encode.stdin.write(pixels.tobytes())
        written += 1
    encode.stdin.close()
    encode.wait()
    decode.kill()
    print(f"Wrote {written} frames ({written / FPS:.2f} s) to {edit['out']}", file=sys.stderr)
    if not getattr(args, "allow_oversize", False):
        max_bytes = getattr(args, "max_bytes", MAX_ASSET_BYTES)
        budget_errors = [
            err for target in (Path(edit["out"]), Path(edit["poster"]))
            if (err := check_asset_budget(target, max_bytes=max_bytes)) is not None
        ]
        if budget_errors:
            sys.exit("\n".join(budget_errors) + "\nraise crf to fit within budget")


def promo(args: argparse.Namespace) -> None:
    edit = load_edit(args.edit)
    width, height = frame_size(edit["raw"])
    factor = edit.get("scale", 3)
    segments = [(seg[0], seg[1], seg[2] if len(seg) > 2 else 1.0) for seg in edit["segments"]]
    plan, out_starts = [], []
    for start, end, speed in segments:
        out_starts.append(len(plan) / PROMO_FPS)
        plan += [start + k * speed / PROMO_FPS for k in range(int(round((end - start) / speed * PROMO_FPS)))]
    plan += [plan[-1]] * int(round(edit.get("hold", 0.0) * PROMO_FPS))

    def to_out(raw_t: float) -> float | None:
        for (start, end, speed), out_start in zip(segments, out_starts, strict=True):
            if start <= raw_t <= end:
                return out_start + (raw_t - start) / speed
        return None

    marks = tap_marks(edit, to_out, factor)
    decode = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-fflags", "+igndts", "-i", edit["raw"], "-vf",
         f"setpts=PTS-STARTPTS,fps={PROMO_FPS},scale=in_color_matrix=bt709:in_range=tv:out_range=pc,format=rgb24",
         "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
    encode = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{width}x{height}",
         "-r", str(PROMO_FPS), "-i", "-", "-vf",
         "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,"
         "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv",
         "-c:v", "libx264", "-preset", "slow", "-crf", str(edit.get("crf", 16)), "-profile:v", "high",
         "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
         "-an", "-movflags", "+faststart", edit["out"]], stdin=subprocess.PIPE)

    frame_bytes = width * height * 3
    poster_index = int(round(edit.get("poster_t", 1.0) * PROMO_FPS))
    icc = SRGB.read_bytes()
    current, index = None, -1
    for written, raw_t in enumerate(plan):
        want = int(round(raw_t * PROMO_FPS))
        while index < want:
            buffer = decode.stdout.read(frame_bytes)
            if len(buffer) < frame_bytes:
                break
            current, index = buffer, index + 1
        image = mark_taps(Image.frombytes("RGB", (width, height), current), marks, written / PROMO_FPS, factor)
        if written == poster_index:
            save_image(image, edit["poster"], icc)
        encode.stdin.write(image.tobytes())
    encode.stdin.close()
    encode.wait()
    decode.kill()
    print(f"Wrote {len(plan)} frames ({len(plan) / PROMO_FPS:.2f} s) to {edit['out']}", file=sys.stderr)


def still(args: argparse.Namespace) -> None:
    image = Image.open(args.capture).convert("RGB")
    band = -(-image.width * OH // OW)
    cropped = image.crop((0, args.top, image.width, args.top + band)).resize((OW, OH), Image.LANCZOS)
    save_image(cropped, args.out, SRGB.read_bytes())
    print(f"Wrote rows {args.top} to {args.top + band} of {args.capture} to {args.out}", file=sys.stderr)
    if not getattr(args, "allow_oversize", False):
        max_bytes = getattr(args, "max_bytes", MAX_ASSET_BYTES)
        budget_error = check_asset_budget(Path(args.out), max_bytes=max_bytes)
        if budget_error is not None:
            sys.exit(budget_error)


def sheet(args: argparse.Namespace) -> None:
    clips = [load_edit(path) for path in args.edits]
    tw, gap, columns, label_height = 480, 14, 4, 34
    mono = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 22)
    heading = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 28)
    sizes = [frame_size(edit["out"]) for edit in clips]
    width = columns * tw + (columns + 1) * gap
    height = gap + sum(50 + (len(edit.get("labels", [])) + columns - 1) // columns
                       * (round(fh * tw / fw) + label_height + gap) for edit, (fw, fh) in zip(clips, sizes, strict=True))
    contact = Image.new("RGB", (width, height), (24, 24, 24))
    draw = ImageDraw.Draw(contact)
    y = gap
    for edit, (fw, fh) in zip(clips, sizes, strict=True):
        th = round(fh * tw / fw)
        draw.text((gap, y + 8), Path(edit["out"]).name, font=heading, fill=(255, 255, 255))
        y += 50
        labels = edit.get("labels", [])
        for i, (t, caption) in enumerate(labels):
            raw = subprocess.run(
                ["ffmpeg", "-v", "error", "-ss", str(t), "-i", edit["out"], "-frames:v", "1",
                 "-vf", "scale=in_color_matrix=bt709:in_range=tv,format=rgb24", "-f", "rawvideo", "-"],
                capture_output=True, check=True).stdout
            thumbnail = Image.frombytes("RGB", (fw, fh), raw).resize((tw, th), Image.LANCZOS)
            x = gap + (i % columns) * (tw + gap)
            top = y + (i // columns) * (th + label_height + gap)
            draw.text((x, top + 4), f"{t:5.2f}s  {caption}", font=mono, fill=(255, 214, 0))
            contact.paste(thumbnail, (x, top + label_height))
        y += ((len(labels) + columns - 1) // columns) * (th + label_height + gap)
    contact.save(args.out, icc_profile=SRGB.read_bytes())
    print(f"Wrote {args.out} ({width}x{height})", file=sys.stderr)


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        description="Record, cut and encode media: What's New's 1024x768 looping HEVC clips with posters and "
                    "its stills, tagged sRGB so they match the app around them, and full-screen H.264 promo "
                    "clips for posting.",
        epilog=EDIT_HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--check-catalog",
        action="store_true",
        help="verify WhatsNewHighlight.catalog slugs, orphaned assets, and size budget offline",
    )
    parser.add_argument("--catalog", type=Path, default=None, help="path to WhatsNewHighlight.swift")
    parser.add_argument("--media-dir", type=Path, default=None, help="path to Resources/WhatsNew directory")
    parser.add_argument(
        "--max-kb",
        type=int,
        default=MAX_ASSET_BYTES // 1024,
        help="maximum allowed asset size in KB (default 400)",
    )
    commands = parser.add_subparsers(dest="command", required=False)
    recording = commands.add_parser("record", help="record a simulator until SIGINT or SIGTERM; "
                                    "writes OUT.start with the epoch of the first frame")
    recording.add_argument("udid")
    recording.add_argument("out")
    clipping = commands.add_parser("clip", help="cut, pan, mark taps, loop and encode one clip from an edit list",
                                   epilog=EDIT_HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    clipping.add_argument("edit")
    clipping.add_argument("--allow-oversize", action="store_true", help="skip the 400 KB budget assertion")
    promoting = commands.add_parser("promo", help="cut, speed up, mark taps and encode a full-screen 60 fps "
                                    "clip from an edit list", epilog=PROMO_HELP,
                                    formatter_class=argparse.RawDescriptionHelpFormatter)
    promoting.add_argument("edit")
    stilling = commands.add_parser("still", help="cut a full-width 4:3 band from a screenshot")
    stilling.add_argument("capture")
    stilling.add_argument("out")
    stilling.add_argument("--top", type=int, required=True, help="first row of the band, in pixels")
    stilling.add_argument("--allow-oversize", action="store_true", help="skip the 400 KB budget assertion")
    sheeting = commands.add_parser("sheet", help="tile each clip's labelled frames into one image for review")
    sheeting.add_argument("out")
    sheeting.add_argument("edits", nargs="+")
    args = parser.parse_args(argv)
    args.max_bytes = args.max_kb * 1024
    if args.check_catalog:
        failures = check_catalog(
            catalog_path=args.catalog,
            media_dir=args.media_dir,
            max_bytes=args.max_bytes,
        )
        raise SystemExit(1 if failures else 0)
    if args.command is None:
        parser.error("a subcommand or --check-catalog is required")
    {"record": record, "clip": clip, "promo": promo, "still": still, "sheet": sheet}[args.command](args)


if __name__ == "__main__":
    main()
