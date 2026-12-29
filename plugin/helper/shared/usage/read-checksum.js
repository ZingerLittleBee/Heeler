import { closeSync, openSync, readSync } from "node:fs";
import zlib from "node:zlib";

const CHUNK = 1 << 20;

export function checksumming(state, onChunk = () => {}) {
  const continued = state.offset > 0;
  if (!zlib.crc32 || state.compressed || (continued && state.read?.offset !== state.offset)) {
    delete state.read;
    return onChunk;
  }
  let { offset, crc } = continued ? state.read : { offset: 0, crc: 0 };
  let tail = [];
  const add = bytes => {
    crc = zlib.crc32(bytes, crc);
    offset += bytes.length;
  };
  return chunk => {
    onChunk();
    const end = chunk.lastIndexOf(10) + 1;
    if (end > 0) {
      tail.forEach(add);
      add(chunk.subarray(0, end));
      tail = [];
      state.read = { offset, crc, grown: continued || undefined };
    }
    if (end < chunk.length) tail.push(chunk.subarray(end));
  };
}

export function stillAsRead(path, state, touched) {
  if (state.rewritten) return false;
  if (state.compressed || state.offset === 0) return true;
  if (state.read?.offset !== state.offset) return false;
  if (!touched && !state.read.grown && state.offset === state.size) return true;
  let fd;
  try {
    fd = openSync(path, "r");
    const buffer = Buffer.allocUnsafe(CHUNK);
    let position = 0;
    let crc = 0;
    while (position < state.offset) {
      const length = readSync(fd, buffer, 0, Math.min(CHUNK, state.offset - position), position);
      if (length <= 0) return false;
      crc = zlib.crc32(buffer.subarray(0, length), crc);
      position += length;
    }
    if (crc !== state.read.crc) return false;
    delete state.read.grown;
    return true;
  } catch {
    return false;
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}
