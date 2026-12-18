// Headless test runner for the tank prototype.
// Boots build/tank.bin the way AMSDOS leaves it (loaded at &4000, run from &4000),
// plays a script of keys, saves screenshots and reports the time each game frame takes.
//
// usage: node run.js <outdir> "<steps>"
//   f<N>          run N frames
//   h<keys>*<N>   hold keys (joined with +) for N frames, then release
//   s<name>       screenshot to <outdir>/<name>.png
//   t             print frame-time statistics so far, then reset them
const fs = require('fs'), path = require('path');
const { Z80 } = require('./z80.js');
global.Z80 = Z80;
const { CPC } = require('./cpc.js');

const ROOT = path.join(__dirname, '..', '..');
const FRAME_T = 312 * 256;   // T-states (4 MHz) in one 50 Hz frame

function symbols() {
  const syms = {};
  for (const line of fs.readFileSync(path.join(ROOT, 'build', 'tank.sym'), 'utf8').split(/\r?\n/)) {
    const m = line.match(/^(\S+)\s+#([0-9A-F]+)/i);
    if (m) syms[m[1]] = parseInt(m[2], 16);
  }
  return syms;
}

function boot() {
  const m = CPC();
  m.load(fs.readFileSync(path.join(ROOT, 'build', 'tank.bin')), 0x4000);
  m.ram.set(fs.readFileSync(path.join(ROOT, 'build', 'gen', 'sprites6.bin')), 6 * 0x4000);   // bank 6, as the BASIC loader leaves it
  m.ram.set(fs.readFileSync(path.join(ROOT, 'build', 'gen', 'sprites7.bin')), 7 * 0x4000);
  m.cpu.pc = 0x4000; m.cpu.sp = 0xBFF0;
  return m;
}

function crc32(buf) {
  let c, crc = 0xffffffff;
  for (let n = 0; n < buf.length; n++) {
    c = (crc ^ buf[n]) & 0xff;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crc = (crc >>> 8) ^ c;
  }
  return (crc ^ 0xffffffff) >>> 0;
}
function png(file, w, h, rgba) {
  const zlib = require('zlib');
  const H = h * 2, raw = Buffer.alloc((w * 3 + 1) * H);
  for (let y = 0; y < H; y++) {
    raw[y * (w * 3 + 1)] = 0;
    const sy = y >> 1;
    for (let x = 0; x < w; x++) {
      const s = (sy * w + x) * 4, d = y * (w * 3 + 1) + 1 + x * 3;
      raw[d] = rgba[s]; raw[d + 1] = rgba[s + 1]; raw[d + 2] = rgba[s + 2];
    }
  }
  const chunk = (type, data) => {
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const td = Buffer.concat([Buffer.from(type), data]);
    const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(td));
    return Buffer.concat([len, td, crc]);
  };
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(H, 4); ihdr[8] = 8; ihdr[9] = 2;
  fs.writeFileSync(file, Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr),
    chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]));
}

if (require.main === module) {
  const out = process.argv[2] || 'shots';
  const steps = (process.argv[3] || 'f100 sstart').split(/\s+/);
  fs.mkdirSync(out, { recursive: true });
  const syms = symbols();
  const m = boot();
  // busy time = from leaving the VSYNC wait (frame_go) to entering it again (frame_wait)
  let nLoads = 0, goT = null, busy = [], waitsAfterGo = 0;
  m.watch = {};
  m.watch[syms.FRAME_GO] = t => { goT = m.frames * FRAME_T + t; };
  let loading = false;       // a frame that draws a new arena (screen dark) is not game time
  m.watch[syms.LOAD_LEVEL] = () => { loading = true; };
  m.watch[syms.FRAME_WAIT] = t => {
    if (loading) { loading = false; goT = null; nLoads++; }
    if (goT !== null) { const us = (m.frames * FRAME_T + t - goT) / 4; busy.push(us); if (us > 19968 && process.env.SHOWOVER) console.log('over', us, 'at frame', m.frames, 'lives', m.ram[syms.LIVES], 'player state', m.ram[syms.TANK0]); goT = null; }
  };
  const stats = () => {
    const b = busy.slice(5);
    if (!b.length) return 'no frames';
    const max = Math.max(...b), avg = b.reduce((a, c) => a + c, 0) / b.length;
    const over = b.filter(v => v > FRAME_T / 4).length;
    const top = [...b].sort((p, q) => q - p).slice(0, 3).map(v => v.toFixed(0)).join(', ');
    return `${b.length} game frames: average ${avg.toFixed(0)} us, slowest ${top} us (budget 19968 us); over budget: ${over}`;
  };
  for (const st of steps) {
    const c = st[0], arg = st.slice(1);
    if (c === 'f') for (let i = 0; i < +arg; i++) m.runFrame();
    else if (c === 'h') {
      const [names, n] = arg.split('*');
      names.split('+').forEach(k => m.pressKey(k, true));
      for (let i = 0; i < (+n || 3); i++) m.runFrame();
      names.split('+').forEach(k => m.pressKey(k, false));
    } else if (c === 's') {
      const rgba = new Uint8Array(m.W * m.H * 4);
      m.toRGBA(rgba, 'colour');
      png(path.join(out, arg + '.png'), m.W, m.H, rgba);
    } else if (c === 't') { console.log(stats()); busy = []; }
    else if (c === 'd') {           // dump tanks and bullets
      const r = a => m.ram[a], w = a => r(a) | (r(a + 1) << 8), sw = a => (w(a) << 16) >> 16;
      for (const n of ['TANK0', 'TANK1', 'TANK2']) {
        const b = syms[n];
        console.log(n, 'st', r(b), 'x', (w(b + 1) / 256).toFixed(2), 'y', (w(b + 3) / 256).toFixed(2),
          'v', sw(b + 5), sw(b + 7), 'ang', r(b + 10), 'tim', r(b + 13), 'hp', r(b + 14), 'inv', r(b + 15),
          'cool', r(b + 16), 'los', r(b + 17));
      }
      for (const n of ['BULLET0', 'BULLET1', 'BULLET2']) {
        const b = syms[n];
        console.log(n, 'on', r(b), 'x', (w(b + 1) / 256).toFixed(1), 'y', (w(b + 3) / 256).toFixed(1),
          'v', sw(b + 5), sw(b + 7), 'bnc', r(b + 9), 'life', r(b + 10));
      }
      console.log('lives', r(syms.LIVES), 'kills', r(syms.KILLS), 'ptile', r(syms.PTILE), 'frame', m.frames);
    }
  }
  console.log(stats());
  console.log(`${m.frames} video frames, pc=${m.cpu.pc.toString(16)}`);
}
module.exports = { symbols, boot, png };
