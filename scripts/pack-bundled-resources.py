#!/usr/bin/env python3
from __future__ import annotations

import json
import lzma
import shutil
import struct
import sys
import zlib
from pathlib import Path


def pack_entries_raw(entries: list[tuple[str, bytes]]) -> bytes:
    ordered = sorted(entries, key=lambda item: item[0])
    seen: set[str] = set()
    payload = bytearray()
    for name, data in ordered:
        if name in seen:
            raise RuntimeError(f"duplicate archive entry: {name}")
        seen.add(name)
        name_bytes = name.encode("utf-8")
        payload.extend(struct.pack(">I", len(name_bytes)))
        payload.extend(name_bytes)
        payload.extend(struct.pack(">I", len(data)))
        payload.extend(data)
    return bytes(payload)


def pack_entries(entries: list[tuple[str, bytes]]) -> bytes:
    return lzma.compress(pack_entries_raw(entries), format=lzma.FORMAT_XZ, preset=9)


def pack_entries_zlib(entries: list[tuple[str, bytes]]) -> bytes:
    compressor = zlib.compressobj(level=9, method=zlib.DEFLATED, wbits=-15)
    raw = pack_entries_raw(entries)
    return compressor.compress(raw) + compressor.flush()


def write_if_changed(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists() and path.read_bytes() == data:
        return
    path.write_bytes(data)


def pack_notices(srcroot: Path, dest: Path) -> None:
    src_notices = srcroot / "Sources" / "Heeler" / "Resources" / "Notices"
    dest_notices = dest / "Notices"
    inventory_bytes = (src_notices / "inventory.json").read_bytes()
    inventory = json.loads(inventory_bytes.decode("utf-8"))
    write_if_changed(dest_notices / "inventory.json", inventory_bytes)
    entries = [(path.name, path.read_bytes()) for path in sorted(src_notices.glob("*.txt"), key=lambda p: p.name)]
    packed_names = {name for name, _ in entries}
    missing = [item["notice"] for item in inventory.get("components", []) if item["notice"] not in packed_names]
    if missing:
        raise RuntimeError(f"missing notice files: {missing}")
    write_if_changed(dest_notices / "notices.lzma", pack_entries(entries))


def pack_helper(srcroot: Path, dest: Path) -> None:
    src_helper = srcroot / "plugin" / "helper"
    manifest_bytes = (src_helper / "manifest.json").read_bytes()
    manifest = json.loads(manifest_bytes.decode("utf-8"))
    entries: list[tuple[str, bytes]] = [("manifest.json", manifest_bytes)]
    for item in manifest["files"]:
        rel = item["path"]
        entries.append((rel, (src_helper / rel).read_bytes()))
    write_if_changed(dest / "helper.zlib", pack_entries_zlib(entries))


def strip_math_fonts(dest: Path) -> None:
    bundle = dest / "SwiftMath_SwiftMath.bundle"
    fonts = bundle / "mathFonts.bundle"
    if not fonts.is_dir():
        return
    if not (fonts / "latinmodern-math.otf").is_file():
        raise RuntimeError(f"Latin Modern Math is missing from {fonts}")
    unused = [
        path
        for path in sorted(fonts.iterdir())
        if path.suffix in {".otf", ".plist", ".py"} and path.stem not in {"latinmodern-math", "Info"}
    ]
    for path in unused:
        path.unlink()
    if unused:
        shutil.rmtree(bundle / "_CodeSignature", ignore_errors=True)


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: pack-bundled-resources.py <srcroot> <resources_dest_dir>", file=sys.stderr)
        return 2
    srcroot = Path(argv[0]).resolve()
    dest = Path(argv[1]).resolve()
    pack_notices(srcroot, dest)
    pack_helper(srcroot, dest)
    strip_math_fonts(dest)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
