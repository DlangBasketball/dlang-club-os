#!/usr/bin/env node
// Offline check of a rendered Swiss QR-bill page (N05 evidence).
//
// Usage: node scripts/qrbill-render-check.mjs <page.png> <payload.txt> <dpi>
//
// The PNG is an A4 page rendered at <dpi> (e.g. `pdftoppm -r 300 -png`). The
// script samples every module centre of the 46 x 46 mm Swiss QR Code at its
// SIX position (67 mm from the left, 17 mm below the slip top, slip = bottom
// 105 mm) and compares it with the module matrix of <payload.txt> encoded
// with error correction M. Modules under the 7 x 7 mm Swiss cross are
// skipped (the decoder recovers them through error correction). Exit code 1
// on any mismatch. Synthetic data only.
import { readFileSync } from "node:fs";
import { PNG } from "pngjs";
import QRCode from "qrcode";

const [pngPath, payloadPath, dpiArg] = process.argv.slice(2);
if (!pngPath || !payloadPath || !dpiArg) {
  console.error("usage: qrbill-render-check.mjs <page.png> <payload.txt> <dpi>");
  process.exit(2);
}
const dpi = Number(dpiArg);
const png = PNG.sync.read(readFileSync(pngPath));
const payload = readFileSync(payloadPath, "utf8");
const qr = QRCode.create(payload, { errorCorrectionLevel: "M" });
const n = qr.modules.size;
const px = (mm) => (mm * dpi) / 25.4;
const pageMm = (png.height * 25.4) / dpi;
const left = 67, top = pageMm - 105 + 17, size = 46, cell = size / n;
const crossLo = size / 2 - 3.5, crossHi = size / 2 + 3.5;

const dark = (xMm, yMm) => {
  const x = Math.round(px(xMm)), y = Math.round(px(yMm));
  const i = (png.width * y + x) << 2;
  const lum = 0.299 * png.data[i] + 0.587 * png.data[i + 1] + 0.114 * png.data[i + 2];
  return lum < 128;
};

let checked = 0, mismatches = 0, skipped = 0;
for (let r = 0; r < n; r++) {
  for (let c = 0; c < n; c++) {
    const cx = (c + 0.5) * cell, cy = (r + 0.5) * cell;
    if (cx > crossLo - cell && cx < crossHi + cell && cy > crossLo - cell && cy < crossHi + cell) { skipped++; continue; }
    checked++;
    if (dark(left + cx, top + cy) !== Boolean(qr.modules.get(r, c))) mismatches++;
  }
}
// Quiet zone: the 5 mm around the code must be white (sample a ring at 2.5 mm).
let quietDark = 0;
for (let k = 0; k <= 40; k++) {
  const s = (k / 40) * size;
  for (const [x, y] of [[left + s, top - 2.5], [left + s, top + size + 2.5], [left - 2.5, top + s], [left + size + 2.5, top + s]]) if (dark(x, y)) quietDark++;
}
const out = {
  png: pngPath, version: qr.version, modules: n, errorCorrection: "M", moduleMm: Number(cell.toFixed(4)),
  checked, skippedUnderCross: skipped, mismatches, quietZoneDarkSamples: quietDark, payloadChars: [...payload].length,
};
console.log(JSON.stringify(out, null, 2));
process.exit(mismatches === 0 && quietDark === 0 ? 0 : 1);
