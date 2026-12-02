#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import signal
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

SRGB = Path("/System/Library/ColorSync/Profiles/sRGB Profile.icc")
OW, OH = 1024, 768
FPS = 30
PAN = 0.4
TAP_LIFE = 0.38
TAP_POINTS = 16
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
    scale = edit.get("scale", 3)
    segments = edit["segments"]
    out_starts, total = [], 0.0
    for start, end in segments:
        out_starts.append(total)
        total += end - start

    def to_out(raw_t: float) -> float | None:
        for (start, end), out_start in zip(segments, out_starts):
            if start <= raw_t <= end:
                return out_start + raw_t - start
        return None

    taps = []
    for line in Path(edit["taps"]).read_text().splitlines():
        kind, x, y, t0, _ = line.split()
        if kind not in ("tap", "press"):
            continue
        raw_t = float(t0) - edit["rec_start"] + edit.get("tap_offset", 0.1)
        at = to_out(raw_t)
        if at is None:
            continue
        taps.append((at, float(x) * scale * s, float(y) * scale * s))
        print(f"{kind} ({x}, {y}) raw {raw_t:.2f} s -> {at:.2f} s", file=sys.stderr)

    decode = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-i", edit["raw"], "-vf",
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
    radius = TAP_POINTS * scale * s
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
        image = Image.fromarray(frame[top:top + OH]).convert("RGBA")
        overlay = Image.new("RGBA", image.size, (0, 0, 0, 0))
        draw = ImageDraw.Draw(overlay)
        for at, x, y in taps:
            age = t - at
            if -0.04 <= age <= TAP_LIFE:
                fade = 1.0 if age < 0.12 else 1.0 - (age - 0.12) / (TAP_LIFE - 0.12)
                r = radius * (1.0 + 0.25 * max(age, 0) / TAP_LIFE)
                cy = y - top
                draw.ellipse([x - r, cy - r, x + r, cy + r], fill=(255, 255, 255, int(110 * fade)),
                             outline=(255, 255, 255, int(200 * fade)), width=3)
        pixels = np.asarray(Image.alpha_composite(image, overlay).convert("RGB"))
        if first is None:
            first = pixels.copy()
        left = count - written
        if fade_frames and left <= fade_frames:
            a = ease(1.0 - (left - 1) / fade_frames)
            pixels = (pixels.astype(np.float32) * (1 - a) + first.astype(np.float32) * a).round().astype(np.uint8)
        if written == poster_index:
            Image.fromarray(pixels).save(edit["poster"], icc_profile=icc)
        encode.stdin.write(pixels.tobytes())
        written += 1
    encode.stdin.close()
    encode.wait()
    decode.kill()
    print(f"Wrote {written} frames ({written / FPS:.2f} s) to {edit['out']}", file=sys.stderr)


def still(args: argparse.Namespace) -> None:
    image = Image.open(args.capture).convert("RGB")
    band = -(-image.width * OH // OW)
    image.crop((0, args.top, image.width, args.top + band)).resize((OW, OH), Image.LANCZOS).save(
        args.out, icc_profile=SRGB.read_bytes())
    print(f"Wrote rows {args.top} to {args.top + band} of {args.capture} to {args.out}", file=sys.stderr)


def sheet(args: argparse.Namespace) -> None:
    clips = [load_edit(path) for path in args.edits]
    tw, th, gap, columns, label_height = 480, 360, 14, 4, 34
    mono = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 22)
    heading = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 28)
    rows = sum((len(edit.get("labels", [])) + columns - 1) // columns for edit in clips)
    width = columns * tw + (columns + 1) * gap
    height = len(clips) * 50 + rows * (th + label_height + gap) + gap
    contact = Image.new("RGB", (width, height), (24, 24, 24))
    draw = ImageDraw.Draw(contact)
    y = gap
    for edit in clips:
        draw.text((gap, y + 8), Path(edit["out"]).name, font=heading, fill=(255, 255, 255))
        y += 50
        labels = edit.get("labels", [])
        for i, (t, caption) in enumerate(labels):
            raw = subprocess.run(
                ["ffmpeg", "-v", "error", "-ss", str(t), "-i", edit["out"], "-frames:v", "1",
                 "-vf", "scale=in_color_matrix=bt709:in_range=tv,format=rgb24", "-f", "rawvideo", "-"],
                capture_output=True, check=True).stdout
            thumbnail = Image.frombytes("RGB", (OW, OH), raw).resize((tw, th), Image.LANCZOS)
            x = gap + (i % columns) * (tw + gap)
            top = y + (i // columns) * (th + label_height + gap)
            draw.text((x, top + 4), f"{t:5.2f}s  {caption}", font=mono, fill=(255, 214, 0))
            contact.paste(thumbnail, (x, top + label_height))
        y += ((len(labels) + columns - 1) // columns) * (th + label_height + gap)
    contact.save(args.out, icc_profile=SRGB.read_bytes())
    print(f"Wrote {args.out} ({width}x{height})", file=sys.stderr)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Record, cut and encode What's New media: 1024x768 looping HEVC clips with posters, "
                    "and stills, tagged sRGB so they match the app around them.",
        epilog=EDIT_HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    recording = commands.add_parser("record", help="record a simulator until SIGINT or SIGTERM; "
                                    "writes OUT.start with the epoch of the first frame")
    recording.add_argument("udid")
    recording.add_argument("out")
    clipping = commands.add_parser("clip", help="cut, pan, mark taps, loop and encode one clip from an edit list",
                                   epilog=EDIT_HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    clipping.add_argument("edit")
    stilling = commands.add_parser("still", help="cut a full-width 4:3 band from a screenshot")
    stilling.add_argument("capture")
    stilling.add_argument("out")
    stilling.add_argument("--top", type=int, required=True, help="first row of the band, in pixels")
    sheeting = commands.add_parser("sheet", help="tile each clip's labelled frames into one image for review")
    sheeting.add_argument("out")
    sheeting.add_argument("edits", nargs="+")
    args = parser.parse_args()
    {"record": record, "clip": clip, "still": still, "sheet": sheet}[args.command](args)


if __name__ == "__main__":
    main()
