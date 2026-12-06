// qr.js - a small QR code maker (byte mode, error correction level M, versions 1-10: up to 213 bytes, plenty for a
// link). Written for Open Cruise Control so the Telegram link can be scanned with a phone; no outside code, nothing
// leaves the computer. qrSvg(text) returns an SVG picture; qrMatrix(text) the grid of dark (true) and light modules.
(function (root) {
  'use strict';
  // Level M: [data codewords per block..., error-correction codewords per block] for versions 1-10.
  const BLOCKS = [null,
    [[16], 10], [[28], 16], [[44], 26], [[32, 32], 18], [[43, 43], 24],
    [[27, 27, 27, 27], 16], [[31, 31, 31, 31], 18], [[38, 38, 39, 39], 22], [[36, 36, 36, 37, 37], 22], [[43, 43, 43, 43, 44], 26]];
  const ALIGN = [null, [], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34], [6, 22, 38], [6, 24, 42], [6, 26, 46], [6, 28, 50]];

  // Arithmetic in GF(256) with the QR polynomial x^8+x^4+x^3+x^2+1.
  const EXP = new Array(512), LOG = new Array(256);
  for (let i = 0, x = 1; i < 255; i++) { EXP[i] = x; LOG[x] = i; x <<= 1; if (x & 256) x ^= 0x11d; }
  for (let i = 255; i < 512; i++) EXP[i] = EXP[i - 255];
  const mul = (a, b) => (a && b) ? EXP[LOG[a] + LOG[b]] : 0;
  function ecBytes(data, n) {
    let gen = [1];                                         // (x - a^0)(x - a^1)...(x - a^(n-1))
    for (let i = 0; i < n; i++) {
      const next = new Array(gen.length + 1).fill(0);
      for (let j = 0; j < gen.length; j++) { next[j] ^= gen[j]; next[j + 1] ^= mul(gen[j], EXP[i]); }
      gen = next;
    }
    const rem = data.concat(new Array(n).fill(0));
    for (let i = 0; i < data.length; i++) {
      const f = rem[i];
      if (f) for (let j = 0; j < gen.length; j++) rem[i + j] ^= mul(gen[j], f);
    }
    return rem.slice(data.length);
  }

  function codewords(bytes, ver) {
    const [sizes, ec] = BLOCKS[ver], cap = sizes.reduce((a, b) => a + b, 0);
    const bits = [];
    const put = (v, n) => { for (let i = n - 1; i >= 0; i--) bits.push((v >> i) & 1); };
    put(4, 4); put(bytes.length, ver < 10 ? 8 : 16); bytes.forEach(b => put(b, 8));
    put(0, Math.min(4, cap * 8 - bits.length));
    while (bits.length % 8) bits.push(0);
    const data = [];
    for (let i = 0; i < bits.length; i += 8) data.push(parseInt(bits.slice(i, i + 8).join(''), 2));
    for (let p = 0; data.length < cap; p ^= 1) data.push(p ? 0x11 : 0xec);
    const blocks = [], ecs = [];
    let k = 0;
    for (const n of sizes) { const b = data.slice(k, k + n); k += n; blocks.push(b); ecs.push(ecBytes(b, ec)); }
    const out = [];
    for (let i = 0; i < Math.max(...sizes); i++) blocks.forEach(b => { if (i < b.length) out.push(b[i]); });
    for (let i = 0; i < ec; i++) ecs.forEach(e => out.push(e[i]));
    return out;
  }

  const MASKS = [(r, c) => (r + c) % 2 === 0, (r) => r % 2 === 0, (r, c) => c % 3 === 0, (r, c) => (r + c) % 3 === 0,
    (r, c) => (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0, (r, c) => (r * c) % 2 + (r * c) % 3 === 0,
    (r, c) => ((r * c) % 2 + (r * c) % 3) % 2 === 0, (r, c) => ((r + c) % 2 + (r * c) % 3) % 2 === 0];

  function bch(value, poly, bitsOut) {                     // remainder of value * x^(bitsOut) divided by poly
    const deg = Math.floor(Math.log2(poly));
    let v = value << deg;
    while (Math.floor(Math.log2(v || 1)) >= deg && v) v ^= poly << (Math.floor(Math.log2(v)) - deg);
    return (value << deg) | v;
  }

  function build(ver, cw, mask) {
    const n = ver * 4 + 17;
    const m = Array.from({ length: n }, () => new Array(n).fill(null));   // null = free for data
    const set = (r, c, v) => { if (r >= 0 && r < n && c >= 0 && c < n) m[r][c] = v; };
    const finder = (r0, c0) => {
      for (let r = -1; r <= 7; r++) for (let c = -1; c <= 7; c++) {
        const ring = Math.max(Math.abs(r - 3), Math.abs(c - 3));
        set(r0 + r, c0 + c, r >= 0 && r <= 6 && c >= 0 && c <= 6 && ring !== 2);
      }
    };
    finder(0, 0); finder(0, n - 7); finder(n - 7, 0);
    for (let i = 8; i < n - 8; i++) { m[6][i] = i % 2 === 0; m[i][6] = i % 2 === 0; }
    const al = ALIGN[ver];
    const last = al.length - 1;
    for (let i = 0; i <= last; i++) for (let j = 0; j <= last; j++) {
      if ((i === 0 && j === 0) || (i === 0 && j === last) || (i === last && j === 0)) continue;   // where the finders are
      const r = al[i], c = al[j];
      for (let dr = -2; dr <= 2; dr++) for (let dc = -2; dc <= 2; dc++) m[r + dr][c + dc] = Math.max(Math.abs(dr), Math.abs(dc)) !== 1;
    }
    m[n - 8][8] = true;                                     // the dark module
    // Format information (level M = 00), 15 bits, twice.
    const fmt = bch((0 << 3) | mask, 0x537, 10) ^ 0x5412;
    for (let i = 0; i < 15; i++) {
      const bit = ((fmt >> i) & 1) === 1;
      if (i < 6) m[i][8] = bit; else if (i === 6) m[7][8] = bit; else if (i === 7) m[8][8] = bit; else if (i === 8) m[8][7] = bit; else m[8][14 - i] = bit;
      if (i < 8) m[8][n - 1 - i] = bit; else m[n - 15 + i][8] = bit;
    }
    if (ver >= 7) {                                         // version information, 18 bits, twice
      const vi = bch(ver, 0x1f25, 12);
      for (let i = 0; i < 18; i++) {
        const bit = ((vi >> i) & 1) === 1, a = Math.floor(i / 3), b = i % 3 + n - 11;
        m[a][b] = bit; m[b][a] = bit;
      }
    }
    // Data, two columns at a time, zig-zag from the bottom right, skipping the timing column.
    const bits = [];
    cw.forEach(b => { for (let i = 7; i >= 0; i--) bits.push((b >> i) & 1); });
    let k = 0, up = true;
    for (let c = n - 1; c > 0; c -= 2) {
      if (c === 6) c--;
      for (let i = 0; i < n; i++) {
        const r = up ? n - 1 - i : i;
        for (const cc of [c, c - 1]) {
          if (m[r][cc] !== null) continue;
          const bit = k < bits.length ? bits[k++] === 1 : false;
          m[r][cc] = MASKS[mask](r, cc) ? !bit : bit;
        }
      }
      up = !up;
    }
    return m;
  }

  function penalty(m) {
    const n = m.length; let p = 0;
    for (let pass = 0; pass < 2; pass++) for (let r = 0; r < n; r++) {   // runs of 5+ in rows, then columns
      let run = 1;
      for (let c = 1; c < n; c++) {
        const a = pass ? m[c][r] : m[r][c], b = pass ? m[c - 1][r] : m[r][c - 1];
        if (a === b) run++; else { if (run >= 5) p += run - 2; run = 1; }
      }
      if (run >= 5) p += run - 2;
    }
    for (let r = 0; r < n - 1; r++) for (let c = 0; c < n - 1; c++) {      // 2x2 blocks
      const v = m[r][c]; if (v === m[r][c + 1] && v === m[r + 1][c] && v === m[r + 1][c + 1]) p += 3;
    }
    const pat = [true, false, true, true, true, false, true, false, false, false, false];
    const rev = pat.slice().reverse();
    for (let r = 0; r < n; r++) for (let c = 0; c <= n - 11; c++) {        // finder-like patterns
      for (const pt of [pat, rev]) {
        let row = true, col = true;
        for (let i = 0; i < 11; i++) { if (m[r][c + i] !== pt[i]) row = false; if (m[c + i][r] !== pt[i]) col = false; }
        if (row) p += 40; if (col) p += 40;
      }
    }
    let dark = 0; m.forEach(row => row.forEach(v => { if (v) dark++; }));
    p += Math.floor(Math.abs(dark * 20 - n * n * 10) / (n * n)) * 10;
    return p;
  }

  function qrMatrix(text) {
    const bytes = Array.from(new TextEncoder().encode(String(text)));
    let ver = 1;
    while (ver <= 10) {
      const cap = BLOCKS[ver][0].reduce((a, b) => a + b, 0);
      if (4 + (ver < 10 ? 8 : 16) + bytes.length * 8 <= cap * 8) break;
      ver++;
    }
    if (ver > 10) throw new Error('Too long for a QR code here (213 bytes at most).');
    const cw = codewords(bytes, ver);
    let best = null, bestP = Infinity;
    for (let mask = 0; mask < 8; mask++) { const m = build(ver, cw, mask), p = penalty(m); if (p < bestP) { best = m; bestP = p; } }
    return best;
  }

  function qrSvg(text, size = 220) {
    const m = qrMatrix(text), n = m.length, q = 4;            // 4 modules of quiet zone
    let d = '';
    for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (m[r][c]) d += `M${c + q} ${r + q}h1v1h-1z`;
    return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${n + 2 * q} ${n + 2 * q}" width="${size}" height="${size}" shape-rendering="crispEdges" role="img" aria-label="QR code"><rect width="100%" height="100%" fill="#fff"/><path d="${d}" fill="#000"/></svg>`;
  }

  root.qrMatrix = qrMatrix; root.qrSvg = qrSvg;
  if (typeof module !== 'undefined' && module.exports) module.exports = { qrMatrix, qrSvg };
})(typeof window !== 'undefined' ? window : (typeof self !== 'undefined' ? self : globalThis));
