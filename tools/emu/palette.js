// Palette comparison sheet: runs the game into a fight, then renders it with several candidate palettes,
// in colour and on a green monitor. usage: node palette.js <out.png>
const fs = require('fs'), path = require('path');
const { Z80 } = require('./z80.js'); global.Z80 = Z80;
const { CPC } = require('./cpc.js');
const ROOT = path.join(__dirname, '..', '..');
const m = CPC();
m.load(fs.readFileSync(path.join(ROOT, 'build', 'tank.bin')), 0x4000);
m.ram.set(fs.readFileSync(path.join(ROOT, 'build', 'gen', 'sprites6.bin')), 6 * 0x4000);   // bank 6, as the BASIC loader leaves it
m.ram.set(fs.readFileSync(path.join(ROOT, 'build', 'gen', 'sprites7.bin')), 7 * 0x4000);
m.cpu.pc = 0x4000; m.cpu.sp = 0xBFF0;
for (let i = 0; i < 200; i++) m.runFrame();
const seq = [['up', 40], ['right', 10], ['up', 30], ['space', 4], ['left', 20], ['up', 30], ['space', 4]];
for (const [k, n] of seq) { m.pressKey(k, true); for (let i = 0; i < n; i++) m.runFrame(); m.pressKey(k, false); }
for (let i = 0; i < 600; i++) { if (i % 40 === 0) m.pressKey('space', true); if (i % 40 === 3) m.pressKey('space', false); m.runFrame(); if (m.ram[0] === 999) break; }
// hardware colour numbers: background, Pine, Ice White, Scarlet
const cands = JSON.parse(process.argv[3] || '[]');
const rows = [];
for (const c of cands) for (const mon of ['colour', 'green']) {
  [0, 1, 2, 3].forEach(i => m.ink[i] = c.hw[i]); m.ink[16] = c.hw[0];
  m.runFrame(); m.runFrame();
  const rgba = new Uint8Array(m.W * m.H * 4); m.toRGBA(rgba, mon);
  rows.push({ name: c.name + ' ' + mon, rgba });
}
const W = m.W, H = m.H, cols = 2, outW = W * cols, outH = H * Math.ceil(rows.length / cols);
const raw = Buffer.alloc((outW * 3 + 1) * outH);
rows.forEach((r, k) => {
  const ox = (k % cols) * W, oy = Math.floor(k / cols) * H;
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) {
    const s = (y * W + x) * 4, d = (oy + y) * (outW * 3 + 1) + 1 + (ox + x) * 3;
    raw[d] = r.rgba[s]; raw[d + 1] = r.rgba[s + 1]; raw[d + 2] = r.rgba[s + 2];
  }
});
const zlib = require('zlib');
function crc32(buf) { let c, crc = 0xffffffff; for (let n = 0; n < buf.length; n++) { c = (crc ^ buf[n]) & 0xff; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; crc = (crc >>> 8) ^ c; } return (crc ^ 0xffffffff) >>> 0; }
const chunk = (t, d) => { const l = Buffer.alloc(4); l.writeUInt32BE(d.length); const td = Buffer.concat([Buffer.from(t), d]); const c = Buffer.alloc(4); c.writeUInt32BE(crc32(td)); return Buffer.concat([l, td, c]); };
const ih = Buffer.alloc(13); ih.writeUInt32BE(outW, 0); ih.writeUInt32BE(outH, 4); ih[8] = 8; ih[9] = 2;
fs.writeFileSync(process.argv[2], Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ih), chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]));
console.log(rows.map(r => r.name).join(' | '));
