// Play-test bot: drives the player through the real keyboard matrix like a person would
// (turn, drive, fire), and reports how the game plays out.
// usage: node play.js [frames] [skill 0..1] [seed] [nododge]
// START=n starts at level n; the slowest game frames are reported too.
const fs = require('fs'), path = require('path');
const { Z80 } = require('./z80.js');
global.Z80 = Z80;
const { CPC } = require('./cpc.js');

const ROOT = path.join(__dirname, '..', '..');
const FRAMES = +(process.argv[2] || 15000);
const SKILL = +(process.argv[3] || 0.7);       // reaction speed and aim discipline
let seed = +(process.argv[4] || 1);
const DODGE = process.argv[5] !== 'nododge';
const OUT = undefined;
const rnd = () => ((seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff);

const syms = {};
for (const line of fs.readFileSync(path.join(ROOT, 'build', 'tank.sym'), 'utf8').split(/\r?\n/)) {
  const mm = line.match(/^(\S+)\s+#([0-9A-F]+)/i);
  if (mm) syms[mm[1]] = parseInt(mm[2], 16);
}
const m = CPC();
m.load(fs.readFileSync(path.join(ROOT, 'build', 'tank.bin')), 0x4000);
m.ram.set(fs.readFileSync(path.join(ROOT, 'build', 'gen', 'sprites6.bin')), 6 * 0x4000);   // bank 6, as the BASIC loader leaves it
m.ram.set(fs.readFileSync(path.join(ROOT, 'build', 'gen', 'sprites7.bin')), 7 * 0x4000);
m.cpu.pc = 0x4000; m.cpu.sp = 0xBFF0;
let goT = null, loading = false;
const busy = [];
m.watch = {};
m.watch[syms.FRAME_GO] = t => { goT = m.frames * 79872 + t; };
m.watch[syms.LOAD_LEVEL] = () => { loading = true; };
// COST=A,B,... times every call of those routines (entry to return) and prints average and worst
const cost = {};
for (const name of (process.env.COST || '').split(',').filter(Boolean)) {
  cost[name] = { n: 0, sum: 0, max: 0 };
  const prev = m.watch[syms[name]];
  m.watch[syms[name]] = t0 => {
    if (prev) prev(t0);
    const ret = m.ram[m.cpu.sp] | (m.ram[m.cpu.sp + 1] << 8), sp = m.cpu.sp, f0 = m.frames, old = m.watch[ret];
    m.watch[ret] = t1 => {
      if (m.cpu.sp !== sp + 2) { if (old) old(t1); return; }
      m.watch[ret] = old;
      if (old) old(t1);
      const us = ((m.frames - f0) * 79872 + t1 - t0) / 4;
      const c = cost[name]; c.n++; c.sum += us; c.max = Math.max(c.max, us); c.frame = (c.frame || 0) + us;
    };
  };
}
// ALLY=1 keeps an ally power-up under the player whenever there is no ally, to test the ally
const allyTest = !!process.env.ALLY;
let allyKills = 0, allyShots = 0, allyPrev = 0, allyFrames = 0, allyLost = 0, allyCarried = 0, allyWas = 0, allyLevel = 0, allyHits = 0, allyHp = 0;
if (allyTest) {
  m.watch[syms.ENEMY_KILLED] = () => { if (m.ram[syms.BSLOT] === 3) allyKills++; };
}
// PROF=A,B,... counts calls to those routines and prints them for every frame over budget
const prof = (process.env.PROF || '').split(',').filter(Boolean), calls = {};
for (const p of prof) m.watch[syms[p]] = () => { calls[p] = (calls[p] || 0) + 1; };
m.watch[syms.FRAME_WAIT] = t => {
  if (loading) loading = false;
  else if (goT !== null) {
    const us = (m.frames * 79872 + t - goT) / 4;
    busy.push(us);
    if ((prof.length || Object.keys(cost).length) && us > 19968)
      console.log(`slow frame ${(us / 1000).toFixed(1)} ms:`, JSON.stringify(calls), Object.entries(cost).map(([k, c]) => `${k} ${((c.frame || 0) / 1000).toFixed(1)}`).join(', '));
  }
  goT = null;
  for (const p of prof) calls[p] = 0;
  for (const c of Object.values(cost)) c.frame = 0;
};
const r = a => m.ram[a], w = a => r(a) | (r(a + 1) << 8), sw = a => (w(a) << 16) >> 16;
const tank = i => {
  const b = syms['TANK' + i];
  return { st: r(b), x: w(b + 1) / 256, y: w(b + 3) / 256, vx: sw(b + 5), vy: sw(b + 7), ang: r(b + 10), inv: r(b + 15), los: r(b + 17), hp: r(b + 14) };
};
const bullet = i => { const b = syms['BULLET' + i]; return { on: r(b), x: w(b + 1) / 256, y: w(b + 3) / 256 }; };
for (let i = 0; i < 160; i++) m.runFrame();            // boot
if (process.env.START) {                                // jump to a level: the game moves on from the one before
  const L = +process.env.START;
  m.ram[syms.LEVEL] = L - 1; m.ram[syms.LEVEL_IDX] = (L - 2 + 64) % 8; m.ram[syms.DONE_T] = 1; m.ram[syms.HOLD_T] = 0;
  for (let i = 0; i < 110; i++) m.runFrame();
}
let map = Array.from({ length: 256 }, (_, i) => r(syms.MAP_TAB + i));
const wall = (x, y) => map[(Math.min(15, Math.floor(y / 12)) << 4) | Math.min(15, Math.floor(x / 12))];
const clearShot = (ax, ay, bx, by) => {
  const d = Math.hypot(bx - ax, by - ay), n = Math.ceil(d / 3);
  for (let k = 1; k < n; k++) if (wall(ax + (bx - ax) * k / n, ay + (by - ay) * k / n)) return false;
  return true;
};
const bfsNext = (from, to) => {                          // next cell on the way from -> to
  const prev = new Int16Array(256).fill(-1); prev[from] = from;
  const q = [from];
  while (q.length) {
    const c = q.shift();
    if (c === to) break;
    for (const d of [-1, 1, -16, 16]) { const n = c + d; if (!map[n] && prev[n] < 0) { prev[n] = c; q.push(n); } }
  }
  if (prev[to] < 0) return from;
  let c = to; while (prev[c] !== from && c !== from) c = prev[c];
  return c;
};
const angTo = (ax, ay, bx, by) => ((Math.atan2(by - ay, bx - ax) * 128 / Math.PI) + 256) & 255;
const sdiff = (a, b) => ((a - b + 384) & 255) - 128;

const keys = ['up', 'down', 'left', 'right', 'space'];
let held = new Set();
const setKeys = want => { for (const k of keys) { const on = want.has(k); if (on !== held.has(k)) m.pressKey(k, on); } held = want; };

let curLevel = 1, wedged = 0, backUp = 0;
const S = { levels: [], deaths: 0, hitsTaken: 0, kills: 0, shots: 0, enemyShots: 0, stuckFrames: 0, enemyIdle: [0, 0],
  aliveFrames: [0, 0], killTimes: [], lifeTimes: [], gameOvers: 0, ricochetKills: 0 };
let lastHp = 3, lastSt = 1, lastLives = 3, lastKills = 0, lastB = [0, 0, 0], lifeStart = 0;
let enemySeen = [0, 0], idleRun = [0, 0], lastPos = [null, null], reaction = 0, plan = new Set();
let shotBounced = false;
for (let f = 0; f < FRAMES; f++) {
  const p = tank(0), e = [tank(1), tank(2)];
  // --- decide (re-plan every few frames: reaction time) ---
  if (--reaction <= 0) {
    reaction = Math.round(2 + (1 - SKILL) * 10 * rnd());
    plan = new Set();
    if (p.st) {
      const live = e.filter(t => t.st);
      live.sort((a, b) => Math.hypot(a.x - p.x, a.y - p.y) - Math.hypot(b.x - p.x, b.y - p.y));
      const tgt = live[0];
      if (tgt) {
        const pa = (p.ang + 8) & 0xF0;                  // the game moves and fires along 16 directions
        if (clearShot(p.x, p.y, tgt.x, tgt.y)) {
          const d = sdiff(angTo(p.x, p.y, tgt.x, tgt.y), p.ang);
          if (d > 5) plan.add('right'); else if (d < -5) plan.add('left');
          if (Math.abs(sdiff(angTo(p.x, p.y, tgt.x, tgt.y), pa)) <= 10 - 6 * (1 - SKILL)) plan.add('space');
          if (Math.hypot(tgt.x - p.x, tgt.y - p.y) > 70 && Math.abs(d) < 24) plan.add('up');
        } else {
          const cell = c => (Math.floor(c.y / 12) << 4) | Math.floor(c.x / 12);
          const nx = bfsNext(cell(p), cell(tgt));
          let gx = (nx & 15) * 12 + 6, gy = (nx >> 4) * 12 + 6;
          const cx = (cell(p) & 15) * 12 + 6, cy = (cell(p) >> 4) * 12 + 6;
          if (((nx - cell(p)) & 15) && Math.abs(p.y - cy) > 3) { gx = cx; gy = cy; }
          if (!((nx - cell(p)) & 15) && Math.abs(p.x - cx) > 3) { gx = cx; gy = cy; }
          const d = sdiff(angTo(p.x, p.y, gx, gy), p.ang);
          if (d > 6) plan.add('right'); else if (d < -6) plan.add('left');
          if (Math.abs(d) < 30) plan.add('up');
        }
      }
    }
  }
  // a person sees an enemy shot coming and drives out of its line
  let want = plan;
  if (backUp > 0) { backUp--; want = new Set(['down', backUp & 16 ? 'left' : 'right']); }   // wedged: reverse out, as a person would
  if (DODGE && p.st) {
    for (const i of [1, 2]) {
      const bb = bullet(i), b0 = m.ram[syms['BULLET' + i]];
      if (!b0) continue;
      const vx = sw(syms['BULLET' + i] + 5) / 256, vy = sw(syms['BULLET' + i] + 7) / 256;
      const dx = p.x - bb.x, dy = p.y - bb.y, along = (dx * vx + dy * vy) / 2;
      const across = Math.abs(dx * vy - dy * vx) / 2;
      if (along > 0 && along < 70 && across < 8 && rnd() < SKILL) {
        want = new Set(plan); want.delete('down'); want.add('up');
        const fwdx = Math.cos(p.ang * Math.PI / 128), fwdy = Math.sin(p.ang * Math.PI / 128);
        if (Math.abs(fwdx * vx + fwdy * vy) / 2 > 0.8) { want.add('right'); want.delete('left'); }   // facing along the shot: turn
      }
    }
  }
  if (want.has('space') && held.has('space')) want.delete('space');   // taps: holding fire slides
  setKeys(want);
  m.runFrame();
  if (process.env.SHOTS && f % 25 === 0 && !r(syms.HOLD_T)) {   // SHOTS=dir saves a screenshot every half second
    const { png } = require('./run.js');
    const rgba = new Uint8Array(m.W * m.H * 4); m.toRGBA(rgba, process.env.GREEN ? 'green' : 'colour');
    fs.mkdirSync(process.env.SHOTS, { recursive: true });
    png(path.join(process.env.SHOTS, `L${r(syms.LEVEL)}_${String(f).padStart(5, '0')}.png`), m.W, m.H, rgba);
  }
  if (allyTest) {
    const st = r(syms.TANK3), lv = r(syms.LEVEL), hp = r(syms.TANK3 + 14);
    if (allyWas && !st && lv === allyLevel && !r(syms.HOLD_T)) allyLost++;
    if (st && allyWas && hp < allyHp && lv === allyLevel) allyHits++;
    if (st && lv !== allyLevel && allyLevel) allyCarried++;
    allyWas = st; allyLevel = lv; allyHp = hp;
    if (st) {
      allyFrames++;
      const on = r(syms.BULLET3); if (on && !allyPrev) allyShots++; allyPrev = on;
    } else if (!r(syms.PU_T) && r(syms.TANK0) && !r(syms.HOLD_T)) {
      m.ram[syms.PU_KIND] = 3; m.ram[syms.PU_X] = r(syms.TANK0 + 2); m.ram[syms.PU_Y] = r(syms.TANK0 + 4); m.ram[syms.PU_T] = 100;
    }
  }
  if (r(syms.LEVEL) !== curLevel) {                     // a new arena
    curLevel = r(syms.LEVEL); map = Array.from({ length: 256 }, (_, i) => r(syms.MAP_TAB + i));
    S.levels.push([curLevel, f]);
  }
  if (process.env.TRACE && f % 1000 === 0) console.log('f', f, 'pc', m.cpu.pc.toString(16), 'game frames', m.ram[syms.FRAME_CTR], 'p', p.st, p.x.toFixed(1), p.y.toFixed(1), 'e', e.map(t => t.st + '@' + t.x.toFixed(0) + ',' + t.y.toFixed(0)).join(' '), 'kills', m.ram[syms.KILLS]);
  // --- observe ---
  const p2 = tank(0), e2 = [tank(1), tank(2)];
  const near = Math.min(...e2.filter(t => t.st).map(t => Math.hypot(t.x - p2.x, t.y - p2.y)), 999);
  if ((p2.st && p2.hp < lastHp && lastSt) || (lastSt && !p2.st)) (S.hitDist = S.hitDist || []).push(Math.round(near));
  const hitNow = (p2.st && p2.hp < lastHp && lastSt) || (lastSt && !p2.st);
  if (hitNow && lastB[0] && !m.ram[syms.BULLET0] && m.ram[syms.BULLET0 + 9] > 0) S.selfHits = (S.selfHits || 0) + 1;
  if (p2.st && p2.hp < lastHp && lastSt) S.hitsTaken++;
  if (lastSt && !p2.st) { S.deaths++; S.hitsTaken++; S.lifeTimes.push(f - lifeStart); }
  if (!lastSt && p2.st) lifeStart = f;
  if (r(syms.LIVES) === 3 && lastLives === 0) S.gameOvers++;
  lastLives = r(syms.LIVES);
  lastHp = p2.hp; lastSt = p2.st;
  const k = r(syms.KILLS);
  if (k > lastKills) { S.kills += k - lastKills; S.killTimes.push(f); }
  lastKills = k;
  const b = [0, 1, 2].map(bullet);
  if (b[0].on && !lastB[0]) S.shots++;
  for (const i of [1, 2]) if (b[i].on && !lastB[i]) S.enemyShots++;
  lastB = b.map(x => x.on);
  if (held.has('up') && p2.st && Math.hypot(p2.x - p.x, p2.y - p.y) < 0.05) { S.stuckFrames++; if (++wedged > 25) { wedged = 0; backUp = 20; } } else wedged = 0;
  for (const i of [0, 1]) {                             // an enemy that neither moves nor aims for 3 s
    const t = e2[i];
    if (!t.st) { idleRun[i] = 0; continue; }
    S.aliveFrames[i]++;
    const moved = lastPos[i] && Math.hypot(t.x - lastPos[i].x, t.y - lastPos[i].y) > 0.02;
    const turned = lastPos[i] && t.ang !== lastPos[i].ang;
    idleRun[i] = (moved || turned || t.los) ? 0 : idleRun[i] + 1;
    if (idleRun[i] === 150) S.enemyIdle[i]++;
    lastPos[i] = { x: t.x, y: t.y, ang: t.ang };
  }
}
const sec = FRAMES / 50;
busy.sort((a, b) => b - a);
console.log(`frame time: slowest ${busy.slice(0, 3).map(x => (x / 1000).toFixed(1)).join(' / ')} ms, over budget ${busy.filter(x => x > 19968).length} of ${busy.length}`);
console.log('levels reached (level @ seconds): ' + S.levels.map(([l, f]) => `${l}@${(f / 50).toFixed(0)}`).join(' '));
const avg = a => a.length ? (a.reduce((x, y) => x + y, 0) / a.length / 50).toFixed(1) + ' s' : '-';
console.log(`skill ${SKILL}${DODGE ? ', dodging' : ''}, ${sec.toFixed(0)} s of play`);
for (const [k, c] of Object.entries(cost)) console.log(`${k}: ${c.n} calls, average ${(c.sum / Math.max(1, c.n)).toFixed(0)} us, worst ${c.max.toFixed(0)} us`);
if (allyTest) console.log(`ally: on the field ${(allyFrames / 50).toFixed(0)} s, shots ${allyShots}, kills ${allyKills}, hits taken ${allyHits}, destroyed ${allyLost}, carried to a new level ${allyCarried}`);
console.log(`kills ${S.kills} (one every ${(sec / Math.max(1, S.kills)).toFixed(1)} s), player shots ${S.shots}, hit rate ${(100 * S.kills / Math.max(1, S.shots)).toFixed(0)}%`);
console.log(`enemy shots ${S.enemyShots}, hits taken ${S.hitsTaken} (${(100 * S.hitsTaken / Math.max(1, S.enemyShots)).toFixed(0)}% of enemy shots)`);
console.log(`of those, own ricochets: ${S.selfHits || 0}`);
console.log(`lives lost ${S.deaths}, average life ${avg(S.lifeTimes)}, game overs ${S.gameOvers}`);
console.log(`player pressing forward but not moving: ${(100 * S.stuckFrames / FRAMES).toFixed(1)}% of frames`);
const hd = (S.hitDist || []).sort((a, b) => a - b);
console.log(`distance to nearest enemy when hit: <40px ${hd.filter(d => d < 40).length}, 40-90 ${hd.filter(d => d >= 40 && d < 90).length}, 90+ ${hd.filter(d => d >= 90).length}`);
console.log(`enemy idle spells (3 s without moving, turning or aiming): ${S.enemyIdle.join(' / ')}`);
if (process.env.DUMPEND) {
  const hits = {}; for (const n of ['UPDATE', 'PLAYER_UPDATE', 'ENEMY_UPDATE', 'TANK_PHYSICS', 'BULLETS_UPDATE', 'BFS_STEP', 'RENDER', 'FLIP', 'AIM_LOCK', 'DRIFT_STATE', 'THRUST']) m.watch[syms[n]] = () => { hits[n] = (hits[n] || 0) + 1; };
  for (let i = 0; i < 10; i++) m.runFrame();
  console.log('calls in 10 frames', JSON.stringify(hits));
  for (const n of ['KEYS', 'HOLD_T', 'DONE_T', 'AL_T', 'AL_DIR', 'FIRE_BUF', 'FIRE_HOLD', 'LIVES', 'KILLS', 'TARGET', 'LEVEL']) console.log(n, r(syms[n]));
  for (const i of [0, 1, 2]) { const b = syms['TANK' + i]; console.log('TANK' + i, Array.from(m.ram.slice(b, b + 25)).join(' ')); }
  for (const n of ['BFS_HEAD', 'BFS_TAIL', 'BFS_GEN', 'BFS_CUR', 'BFS_BUILD', 'PTILE']) console.log(n, r(syms[n]));
  const cur = r(syms.BFS_CUR) * 256; let rows = '';
  for (let y = 0; y < 16; y++) { rows += Array.from(m.ram.slice(cur + y * 16, cur + y * 16 + 16)).map(v => v === 255 ? ' #' : String(v % 100).padStart(2)).join('') + '\n'; }
  console.log(rows);
  console.log('pc', m.cpu.pc.toString(16), 'sp', m.cpu.sp.toString(16), 'iff', m.cpu.iff1);
}
