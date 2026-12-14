export function qrPath(size: number): string {
  const far = size - 8;
  let path = '';
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const fx = x < 8 ? x : x >= far ? x - far - 1 : -9;
      const fy = y < 8 ? y : y >= far ? y - far - 1 : -9;
      let on: boolean;
      if (fx > -9 && fy > -9 && !(x >= far && y >= far)) {
        const ring = Math.max(Math.abs(fx - 3), Math.abs(fy - 3));
        on = ring === 3 || ring < 2;
      } else {
        let h = Math.imul(x + 1, 374761393) ^ Math.imul(y + 1, 668265263);
        h = Math.imul(h ^ (h >>> 13), 1274126177);
        on = ((h ^ (h >>> 16)) >>> 0) % 100 < 46;
      }
      if (on) path += `M${x} ${y}h1v1h-1z`;
    }
  }
  return path;
}
