// Minimal Amstrad CPC 6128 hardware, ROM-less (copied from the Kastro CPC project; adds m.watch PC hooks).
// Gate Array (inks, mode, interrupts, RAM banking), CRTC (screen base, sizes),
// 8255 PPI, AY-3-8912 registers + sound synthesis, keyboard matrix, 300 Hz interrupts.
'use strict';
const Z80core = (typeof module !== 'undefined') ? require('./z80.js').Z80 : window.Z80;

// Hardware colour number -> RGB (levels 0, 50%, 100%) and firmware number (green-screen brightness order)
const HW = [
  [1, 1, 1], [1, 1, 1], [0, 2, 1], [2, 2, 1], [0, 0, 1], [2, 0, 1], [0, 1, 1], [2, 1, 1],
  [2, 0, 1], [2, 2, 1], [2, 2, 0], [2, 2, 2], [2, 0, 0], [2, 0, 2], [2, 1, 0], [2, 1, 2],
  [0, 0, 1], [0, 2, 1], [0, 2, 0], [0, 2, 2], [0, 0, 0], [0, 0, 2], [0, 1, 0], [0, 1, 2],
  [1, 0, 1], [1, 2, 1], [1, 2, 0], [1, 2, 2], [1, 0, 0], [1, 0, 2], [1, 1, 0], [1, 1, 2],
].map(([r, g, b]) => ({ rgb: [r, g, b].map(v => [0, 0x80, 0xff][v]), fw: g * 9 + r * 3 + b }));

// Key names -> [line, bit]
const KEYS = {
  up: [0, 0], right: [0, 1], down: [0, 2], f9: [0, 3], f6: [0, 4], f3: [0, 5], enter: [0, 6], fdot: [0, 7],
  left: [1, 0], copy: [1, 1], f7: [1, 2], f8: [1, 3], f5: [1, 4], f1: [1, 5], f2: [1, 6], f0: [1, 7],
  clr: [2, 0], '[': [2, 1], return: [2, 2], ']': [2, 3], f4: [2, 4], shift: [2, 5], '\\': [2, 6], ctrl: [2, 7],
  '^': [3, 0], '-': [3, 1], '@': [3, 2], p: [3, 3], ';': [3, 4], ':': [3, 5], '/': [3, 6], '.': [3, 7],
  0: [4, 0], 9: [4, 1], o: [4, 2], i: [4, 3], l: [4, 4], k: [4, 5], m: [4, 6], ',': [4, 7],
  8: [5, 0], 7: [5, 1], u: [5, 2], y: [5, 3], h: [5, 4], j: [5, 5], n: [5, 6], space: [5, 7],
  6: [6, 0], 5: [6, 1], r: [6, 2], t: [6, 3], g: [6, 4], f: [6, 5], b: [6, 6], v: [6, 7],
  4: [7, 0], 3: [7, 1], e: [7, 2], w: [7, 3], s: [7, 4], d: [7, 5], c: [7, 6], x: [7, 7],
  1: [8, 0], 2: [8, 1], esc: [8, 2], q: [8, 3], tab: [8, 4], a: [8, 5], caps: [8, 6], z: [8, 7],
  jup: [9, 0], jdown: [9, 1], jleft: [9, 2], jright: [9, 3], fire2: [9, 4], fire1: [9, 5], del: [9, 7],
};

function CPC() {
  const m = {};
  const ram = new Uint8Array(128 * 1024);   // 6128: base 64K + extra 64K
  m.ram = ram;
  // RAM banking: for each 16K slot, the 16K block number (0..7)
  const BANKS = [[0, 1, 2, 3], [0, 1, 2, 7], [4, 5, 6, 7], [0, 3, 2, 7], [0, 4, 2, 3], [0, 5, 2, 3], [0, 6, 2, 3], [0, 7, 2, 3]];
  let map = BANKS[0];
  const rd = a => ram[(map[a >> 14] << 14) | (a & 0x3fff)];
  const wr = (a, v) => { ram[(map[a >> 14] << 14) | (a & 0x3fff)] = v; };

  // Gate array
  const ink = new Uint8Array(17).fill(20); let pen = 0, mode = 1, nextMode = 1;
  // CRTC
  const crtc = new Uint8Array(18); let crtcSel = 0;
  [63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0, 0, 0, 0, 0].forEach((v, i) => crtc[i] = v);
  // PPI + PSG
  let ppiA = 0, ppiC = 0, ppiCtrl = 0x82, psgSel = 0;
  const psg = new Uint8Array(16);
  const keys = new Uint8Array(10).fill(0xff);
  m.keys = keys;
  m.psg = psg;
  m.psgWrites = []; // [tstate, reg, value] for audio
  let line = 0, intCounter = 0, intPending = false, vsync = 0, vsyncLeft = 0, vsyncLine = 0, frameT = 0;
  const T_LINE = 256;

  const io = {
    read: rd, write: wr,
    inp(port) {
      let v = 0xff;
      if (!(port & 0x0800)) {
        const r = (port >> 8) & 3;
        if (r === 0) { // port A: PSG data
          if ((ppiC >> 6) === 1) v = psgRead(); else v = ppiA;
        } else if (r === 1) v = 0x7e | (vsync ? 1 : 0);
        else if (r === 2) v = ppiC;
      }
      return v;
    },
    out(port, v) {
      if ((port & 0xc000) === 0x4000) gaWrite(v);
      if (!(port & 0x4000)) {
        const r = (port >> 8) & 3;
        if (r === 0) crtcSel = v & 31;
        else if (r === 1) { if (crtcSel < 18) crtc[crtcSel] = v; }
      }
      if (!(port & 0x0800)) {
        const r = (port >> 8) & 3;
        if (r === 0) { ppiA = v; psgControl(); }
        else if (r === 2) { ppiC = v; psgControl(); }
        else if (r === 3) {
          if (v & 0x80) { ppiCtrl = v; ppiA = 0; ppiC = 0; }
          else { const b = (v >> 1) & 7; if (v & 1) ppiC |= 1 << b; else ppiC &= ~(1 << b); psgControl(); }
        }
      }
    },
  };
  function gaWrite(v) {
    switch (v >> 6) {
      case 0: pen = (v & 0x10) ? 16 : (v & 15); break;
      case 1: ink[pen] = v & 31; break;
      case 2: nextMode = v & 3; if (v & 0x10) { intCounter = 0; intPending = false; } break;
      case 3: map = BANKS[v & 7]; m.cfg = v & 7; break;
    }
  }
  function psgRead() { const r = psgSel; if (r === 14) return keys[ppiC & 15] ?? 0xff; return r < 16 ? psg[r] : 0xff; }
  function psgControl() {
    switch (ppiC >> 6) {
      case 3: psgSel = ppiA & 15; break;
      case 2: if (psgSel < 14) { psg[psgSel] = ppiA; m.psgWrites.push([cpu.t + frameT, psgSel, ppiA]); } break;
    }
  }
  const cpu = Z80core(io);
  cpu.t = 0;
  m.cpu = cpu;
  m.ink = ink;
  m.crtc = crtc;
  m.setBank = c => { map = BANKS[c & 7]; };

  // ---- video: one 384x272 frame, 32px border around 320x200 (mode 1 pixels) ----
  const W = 768, Hh = 272, BX = 64, BY = 36;
  m.W = W; m.H = Hh;
  const fb = new Uint8Array(W * Hh);   // hardware colour numbers per pixel
  m.fb = fb;
  function renderLine(ln, total) {
    // ln: raster line counted from frame start (0 = first displayed line)
    const R9 = crtc[9] + 1, rows = crtc[6], dispLines = rows * R9;
    const y = ln >= total - BY ? ln - total + BY : ln + BY;
    if (y < 0 || y >= Hh) return;
    const row = fb.subarray(y * W, y * W + W);
    const border = ink[16];
    if (ln < 0 || ln >= dispLines) { row.fill(border); return; }
    const md = mode;
    const crow = Math.floor(ln / R9), ra = ln % R9;
    const ma = ((crtc[12] << 8) | crtc[13]) + crow * crtc[1];
    const base = ((ma >> 12) & 3) << 14;
    const width = crtc[1] * 2;
    const left = BX + (40 - crtc[1]) * 16 - (crtc[2] - 46) * 16;
    row.fill(border);
    let x = left;
    for (let i = 0; i < width; i++) {
      const addr = base | ((ra & 7) << 11) | (((ma & 0x3ff) * 2 + i) & 0x7ff);
      const b = ram[addr];
      if (md === 1) {
        for (let p = 0; p < 4; p++) {
          const c = ink[((b >> (7 - p)) & 1) | (((b >> (3 - p)) & 1) << 1)];
          if (x >= 0 && x + 1 < W) { row[x] = c; row[x + 1] = c; } x += 2;
        }
      } else if (md === 0) {
        const p0 = ((b >> 7) & 1) | (((b >> 3) & 1) << 1) | (((b >> 5) & 1) << 2) | (((b >> 1) & 1) << 3);
        const p1 = ((b >> 6) & 1) | (((b >> 2) & 1) << 1) | (((b >> 4) & 1) << 2) | ((b & 1) << 3);
        for (const p of [p0, p1]) { const c = ink[p]; for (let k = 0; k < 4; k++) { if (x >= 0 && x < W) row[x] = c; x++; } }
      } else {
        for (let p = 0; p < 8; p++) { const c = ink[(b >> (7 - p)) & 1]; if (x >= 0 && x < W) row[x] = c; x++; }
      }
    }
  }

  // ---- timing: run one 50 Hz frame (312 lines) ----
  m.frames = 0;
  m.runFrame = function () {
    const R9 = crtc[9] + 1;
    const total = (crtc[4] + 1) * R9 + crtc[5];
    const vStart = crtc[7] * R9;
    m.psgWrites = [];
    frameT = 0;
    for (let ln = 0; ln < total; ln++) {
      // run one scan line of CPU time
      while (cpu.t < T_LINE) {
        if (intPending && cpu.iff1 && !cpu.eiDelay) {
          const t = cpu.interrupt();
          if (t) { cpu.t += 20; intPending = false; intCounter &= 0x1f; continue; }
        }
        let t = cpu.step();
        cpu.t += (t + 3) & ~3;         // CPC: every instruction stretched to whole microseconds
        if (m.watch) { const f = m.watch[cpu.pc]; if (f) f(frameT + cpu.t); }
      }
      cpu.t -= T_LINE; frameT += T_LINE;
      // end of line: HSYNC
      mode = nextMode;
      renderLine(ln, total);
      if (ln === vStart) { vsync = 1; vsyncLeft = 8; vsyncLine = 0; }
      if (vsync) {
        vsyncLine++;
        if (vsyncLine === 2) { if (intCounter >= 32) intPending = true; intCounter = 0; }
        if (--vsyncLeft === 0) vsync = 0;
      }
      if (++intCounter === 52) { intCounter = 0; intPending = true; }
    }
    m.frames++;
  };
  m.pressKey = (name, down) => {
    const k = KEYS[name]; if (!k) throw new Error('key ' + name);
    if (down) keys[k[0]] &= ~(1 << k[1]); else keys[k[0]] |= 1 << k[1];
  };
  m.releaseAll = () => keys.fill(0xff);
  m.load = function (bytes, addr) { for (let i = 0; i < bytes.length; i++) ram[(addr + i) & 0xffff] = bytes[i]; };
  // RGB image; monitor: 'colour' or 'green'
  m.toRGBA = function (out, monitor) {
    for (let i = 0; i < fb.length; i++) {
      const h = HW[fb[i]];
      let r, g, b;
      if (monitor === 'green') {
        const l = h.fw / 26;
        r = Math.round(20 + 50 * l * l); g = Math.round(28 + 227 * l); b = Math.round(18 + 60 * l * l);
      } else [r, g, b] = h.rgb;
      out[i * 4] = r; out[i * 4 + 1] = g; out[i * 4 + 2] = b; out[i * 4 + 3] = 255;
    }
  };
  return m;
}

// ---- AY-3-8912 synth (for the browser player), 1 MHz clock ----
function AY(rate) {
  const reg = new Uint8Array(16);
  let tc = [0, 0, 0], tout = [0, 0, 0], nc = 0, nout = 1, lfsr = 1, ec = 0, estep = 0, eholding = false, edir = 1, evol = 0;
  const vol = [0, 0.0106, 0.0150, 0.0222, 0.0320, 0.0466, 0.0665, 0.1075, 0.1265, 0.2050, 0.2921, 0.3734, 0.4925, 0.6353, 0.8056, 1];
  const step = 1e6 / 8 / rate; // AY ticks (clock/8) per sample
  let acc = 0;
  function write(r, v) {
    reg[r] = v;
    if (r === 13) { estep = 0; eholding = false; edir = (v & 4) ? 1 : -1; evol = edir > 0 ? 0 : 15; ec = 0; }
  }
  function tick() {
    for (let c = 0; c < 3; c++) {
      const per = (reg[c * 2] | ((reg[c * 2 + 1] & 15) << 8)) || 1;
      if (++tc[c] >= per) { tc[c] = 0; tout[c] ^= 1; }
    }
    const np = (reg[6] & 31) || 1;
    if (++nc >= np * 2) { nc = 0; const bit = (lfsr ^ (lfsr >> 3)) & 1; lfsr = (lfsr >> 1) | (bit << 16); nout = lfsr & 1; }
    const ep = (reg[11] | (reg[12] << 8)) || 1;
    if (++ec >= ep * 2) {
      ec = 0;
      if (!eholding) {
        evol += edir;
        if (evol > 15 || evol < 0) {
          const sh = reg[13];
          if (!(sh & 8)) { eholding = true; evol = 0; }
          else if (sh & 1) { eholding = true; evol = ((sh & 2) ? 1 : 0) ^ ((sh & 4) ? 1 : 0) ? 15 : 0; }
          else if (sh & 2) { edir = -edir; evol = edir > 0 ? 0 : 15; }
          else evol = edir > 0 ? 0 : 15;
        }
      }
    }
  }
  function sample() {
    acc += step;
    while (acc >= 1) { tick(); acc -= 1; }
    let s = 0;
    const mix = reg[7];
    for (let c = 0; c < 3; c++) {
      const tOn = !(mix & (1 << c)), nOn = !(mix & (8 << c));
      const on = (tOn ? tout[c] : 1) & (nOn ? nout : 1);
      const a = reg[8 + c];
      const v = (a & 16) ? vol[Math.max(0, Math.min(15, evol))] : vol[a & 15];
      s += on ? v : 0;
    }
    return s / 3;
  }
  return { write, sample, reg };
}

if (typeof module !== 'undefined') module.exports = { CPC, AY, HW, KEYS };
else { window.CPC = CPC; window.AY = AY; window.CPC_HW = HW; window.CPC_KEYS = KEYS; }
