export async function* jsonLines(input, start = 0, skip = 0, onChunk = () => {}) {
  let fragments = [];
  let length = 0;
  let offset = start;
  for await (let chunk of input) {
    onChunk();
    if (skip >= chunk.length) { skip -= chunk.length; continue; }
    if (skip) { chunk = chunk.subarray(skip); skip = 0; }
    let from = 0;
    let newline;
    while ((newline = chunk.indexOf(10, from)) >= 0) {
      let slice;
      if (length === 0) {
        slice = chunk.subarray(from, newline);
        offset += slice.length + 1;
      } else {
        const part = chunk.subarray(from, newline);
        fragments.push(part);
        length += part.length;
        offset += length + 1;
        slice = Buffer.concat(fragments, length);
        fragments = [];
        length = 0;
      }
      let line = null;
      try { line = JSON.parse(slice.toString("utf8")); } catch {}
      yield { line, offset };
      from = newline + 1;
    }
    if (from < chunk.length) {
      fragments.push(chunk.subarray(from));
      length += chunk.length - from;
    }
  }
}

export async function forEachJsonLine(input, { start = 0, skip = 0, onChunk = () => {}, shouldParse = null, onLine, onSkipped = null }) {
  let fragments = [];
  let length = 0;
  let offset = start;
  for await (let chunk of input) {
    onChunk(chunk);
    if (skip >= chunk.length) { skip -= chunk.length; continue; }
    if (skip) { chunk = chunk.subarray(skip); skip = 0; }
    let from = 0;
    let newline;
    while ((newline = chunk.indexOf(10, from)) >= 0) {
      let slice;
      if (length === 0) {
        slice = chunk.subarray(from, newline);
        offset += slice.length + 1;
      } else {
        const part = chunk.subarray(from, newline);
        fragments.push(part);
        length += part.length;
        offset += length + 1;
        slice = Buffer.concat(fragments, length);
        fragments = [];
        length = 0;
      }
      if (shouldParse !== null && !shouldParse(slice)) {
        if (onSkipped !== null) onSkipped(offset);
      } else {
        let line = null;
        try { line = JSON.parse(slice.toString("utf8")); } catch {}
        const pending = onLine(line, offset);
        if (pending !== undefined && typeof pending?.then === "function") await pending;
      }
      from = newline + 1;
    }
    if (from < chunk.length) {
      fragments.push(chunk.subarray(from));
      length += chunk.length - from;
    }
  }
}
