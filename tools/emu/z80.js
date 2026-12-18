// Z80 CPU core for the Kastro CPC player and test harness.
// Written for this project. Documented instructions, the common undocumented
// ones (IXH/IXL/IYH/IYL, SLL, DDCB/FDCB register copies, flags bits 3/5).
'use strict';
function Z80(bus) {
  // bus: { read(a), write(a,v), inp(port), out(port,v), ack() }
  const S = 0x80, Z = 0x40, Y = 0x20, H = 0x10, X = 0x08, P = 0x04, N = 0x02, CF = 0x01;
  const sz53 = new Uint8Array(256), sz53p = new Uint8Array(256), par = new Uint8Array(256);
  for (let i = 0; i < 256; i++) {
    let p = 1; for (let b = 0; b < 8; b++) if (i & (1 << b)) p ^= 1;
    par[i] = p ? P : 0;
    sz53[i] = (i & (S | Y | X)) | (i ? 0 : Z);
    sz53p[i] = sz53[i] | par[i];
  }
  const cpu = {
    a: 0xff, f: 0xff, b: 0, c: 0, d: 0, e: 0, h: 0, l: 0,
    a_: 0, f_: 0, b_: 0, c_: 0, d_: 0, e_: 0, h_: 0, l_: 0,
    ix: 0xffff, iy: 0xffff, sp: 0xffff, pc: 0, i: 0, r: 0,
    iff1: 0, iff2: 0, im: 0, halted: 0, wz: 0, eiDelay: 0, t: 0,
  };
  const rd = bus.read, wr = bus.write;
  const rd16 = a => rd(a & 0xffff) | (rd((a + 1) & 0xffff) << 8);
  const wr16 = (a, v) => { wr(a & 0xffff, v & 0xff); wr((a + 1) & 0xffff, (v >> 8) & 0xff); };
  const fetch = () => { const v = rd(cpu.pc); cpu.pc = (cpu.pc + 1) & 0xffff; return v; };
  const fetch16 = () => { const v = rd16(cpu.pc); cpu.pc = (cpu.pc + 2) & 0xffff; return v; };
  const push = v => { cpu.sp = (cpu.sp - 2) & 0xffff; wr16(cpu.sp, v); };
  const pop = () => { const v = rd16(cpu.sp); cpu.sp = (cpu.sp + 2) & 0xffff; return v; };
  const incR = () => { cpu.r = (cpu.r & 0x80) | ((cpu.r + 1) & 0x7f); };

  const getBC = () => (cpu.b << 8) | cpu.c, setBC = v => { cpu.b = (v >> 8) & 255; cpu.c = v & 255; };
  const getDE = () => (cpu.d << 8) | cpu.e, setDE = v => { cpu.d = (v >> 8) & 255; cpu.e = v & 255; };
  const getHL = () => (cpu.h << 8) | cpu.l, setHL = v => { cpu.h = (v >> 8) & 255; cpu.l = v & 255; };
  const getAF = () => (cpu.a << 8) | cpu.f, setAF = v => { cpu.a = (v >> 8) & 255; cpu.f = v & 255; };

  // ---- ALU ----
  function add8(v) { const a = cpu.a, r = a + v; cpu.f = sz53[r & 255] | (r >> 8 & 1) | ((a ^ v ^ r) & H) | (((a ^ ~v) & (a ^ r) & 0x80) >> 5); cpu.a = r & 255; }
  function adc8(v) { const a = cpu.a, r = a + v + (cpu.f & 1); cpu.f = sz53[r & 255] | (r >> 8 & 1) | ((a ^ v ^ r) & H) | (((a ^ ~v) & (a ^ r) & 0x80) >> 5); cpu.a = r & 255; }
  function sub8(v) { const a = cpu.a, r = a - v; cpu.f = sz53[r & 255] | N | (r >> 8 & 1) | ((a ^ v ^ r) & H) | (((a ^ v) & (a ^ r) & 0x80) >> 5); cpu.a = r & 255; }
  function sbc8(v) { const a = cpu.a, r = a - v - (cpu.f & 1); cpu.f = sz53[r & 255] | N | (r >> 8 & 1) | ((a ^ v ^ r) & H) | (((a ^ v) & (a ^ r) & 0x80) >> 5); cpu.a = r & 255; }
  function and8(v) { cpu.a &= v; cpu.f = sz53p[cpu.a] | H; }
  function xor8(v) { cpu.a = (cpu.a ^ v) & 255; cpu.f = sz53p[cpu.a]; }
  function or8(v) { cpu.a = (cpu.a | v) & 255; cpu.f = sz53p[cpu.a]; }
  function cp8(v) { const a = cpu.a, r = a - v; cpu.f = (sz53[r & 255] & ~(Y | X)) | (v & (Y | X)) | N | (r >> 8 & 1) | ((a ^ v ^ r) & H) | (((a ^ v) & (a ^ r) & 0x80) >> 5); }
  function alu(op, v) {
    switch (op) { case 0: add8(v); break; case 1: adc8(v); break; case 2: sub8(v); break; case 3: sbc8(v); break;
      case 4: and8(v); break; case 5: xor8(v); break; case 6: or8(v); break; default: cp8(v); }
  }
  function inc8(v) { const r = (v + 1) & 255; cpu.f = (cpu.f & CF) | sz53[r] | ((r & 15) === 0 ? H : 0) | (r === 0x80 ? P : 0); return r; }
  function dec8(v) { const r = (v - 1) & 255; cpu.f = (cpu.f & CF) | N | sz53[r] | ((v & 15) === 0 ? H : 0) | (r === 0x7f ? P : 0); return r; }
  function add16(a, b) { const r = a + b; cpu.f = (cpu.f & (S | Z | P)) | (r >> 16 & 1) | (((a ^ b ^ r) >> 8) & H) | ((r >> 8) & (Y | X)); cpu.wz = (a + 1) & 0xffff; return r & 0xffff; }
  function adc16(b) { const a = getHL(), r = a + b + (cpu.f & 1); cpu.wz = (a + 1) & 0xffff;
    cpu.f = (r >> 16 & 1) | (((a ^ b ^ r) >> 8) & H) | (((a ^ ~b) & (a ^ r) & 0x8000) >> 13) | ((r >> 8) & (S | Y | X)) | ((r & 0xffff) ? 0 : Z); setHL(r & 0xffff); }
  function sbc16(b) { const a = getHL(), r = a - b - (cpu.f & 1); cpu.wz = (a + 1) & 0xffff;
    cpu.f = N | (r >> 16 & 1) | (((a ^ b ^ r) >> 8) & H) | (((a ^ b) & (a ^ r) & 0x8000) >> 13) | ((r >> 8) & (S | Y | X)) | ((r & 0xffff) ? 0 : Z); setHL(r & 0xffff); }
  function rot(op, v) { // CB 00-3F
    let c, r;
    switch (op) {
      case 0: c = v >> 7; r = ((v << 1) | c) & 255; break;           // RLC
      case 1: c = v & 1; r = (v >> 1) | (c << 7); break;             // RRC
      case 2: c = v >> 7; r = ((v << 1) | (cpu.f & 1)) & 255; break; // RL
      case 3: c = v & 1; r = (v >> 1) | ((cpu.f & 1) << 7); break;   // RR
      case 4: c = v >> 7; r = (v << 1) & 255; break;                 // SLA
      case 5: c = v & 1; r = (v >> 1) | (v & 0x80); break;           // SRA
      case 6: c = v >> 7; r = ((v << 1) | 1) & 255; break;           // SLL
      default: c = v & 1; r = v >> 1;                                // SRL
    }
    cpu.f = sz53p[r] | c; return r;
  }
  function bit(n, v, xy) { cpu.f = (cpu.f & CF) | H | (sz53p[v & (1 << n)] & ~(Y | X)) | (xy & (Y | X)); }
  function daa() {
    let a = cpu.a, f = cpu.f, add = 0, c = f & CF;
    if ((f & H) || (a & 15) > 9) add = 6;
    if (c || a > 0x99) { add |= 0x60; c = 1; }
    let r;
    if (f & N) { r = (a - add) & 255; cpu.f = (f & N) | c | (((a ^ r) & H)) | sz53p[r]; }
    else { r = (a + add) & 255; cpu.f = c | ((a ^ r) & H) | sz53p[r]; }
    cpu.a = r;
  }

  // ---- register access by 3-bit code; idx: 0 HL, 1 IX, 2 IY ----
  function getr(r, idx) {
    switch (r) {
      case 0: return cpu.b; case 1: return cpu.c; case 2: return cpu.d; case 3: return cpu.e;
      case 4: return idx === 0 ? cpu.h : idx === 1 ? cpu.ix >> 8 : cpu.iy >> 8;
      case 5: return idx === 0 ? cpu.l : idx === 1 ? cpu.ix & 255 : cpu.iy & 255;
      case 7: return cpu.a;
    }
    throw new Error('getr 6');
  }
  function setr(r, v, idx) {
    switch (r) {
      case 0: cpu.b = v; break; case 1: cpu.c = v; break; case 2: cpu.d = v; break; case 3: cpu.e = v; break;
      case 4: if (idx === 0) cpu.h = v; else if (idx === 1) cpu.ix = (cpu.ix & 255) | (v << 8); else cpu.iy = (cpu.iy & 255) | (v << 8); break;
      case 5: if (idx === 0) cpu.l = v; else if (idx === 1) cpu.ix = (cpu.ix & 0xff00) | v; else cpu.iy = (cpu.iy & 0xff00) | v; break;
      case 7: cpu.a = v; break;
    }
  }
  const getXY = idx => idx === 0 ? getHL() : idx === 1 ? cpu.ix : cpu.iy;
  const setXY = (idx, v) => { if (idx === 0) setHL(v); else if (idx === 1) cpu.ix = v; else cpu.iy = v; };
  function memAddr(idx) { // address of (HL)/(IX+d)/(IY+d); fetches displacement
    if (idx === 0) return getHL();
    const d = fetch(); const a = (getXY(idx) + (d < 128 ? d : d - 256)) & 0xffff; cpu.wz = a; return a;
  }
  function getRP(p, idx) { switch (p) { case 0: return getBC(); case 1: return getDE(); case 2: return getXY(idx); default: return cpu.sp; } }
  function setRP(p, v, idx) { switch (p) { case 0: setBC(v); break; case 1: setDE(v); break; case 2: setXY(idx, v); break; default: cpu.sp = v; } }
  function cond(c) {
    const f = cpu.f;
    switch (c) { case 0: return !(f & Z); case 1: return !!(f & Z); case 2: return !(f & CF); case 3: return !!(f & CF);
      case 4: return !(f & P); case 5: return !!(f & P); case 6: return !(f & S); default: return !!(f & S); }
  }

  // ---- CB prefix ----
  function execCB() {
    incR();
    const op = fetch(), x = op >> 6, y = (op >> 3) & 7, z = op & 7;
    if (z === 6) {
      const a = getHL(); let v = rd(a);
      if (x === 0) { wr(a, rot(y, v)); return 15; }
      if (x === 1) { bit(y, v, cpu.wz >> 8); return 12; }
      if (x === 2) { wr(a, v & ~(1 << y)); return 15; }
      wr(a, v | (1 << y)); return 15;
    }
    let v = getr(z, 0);
    if (x === 0) setr(z, rot(y, v), 0);
    else if (x === 1) bit(y, v, v);
    else if (x === 2) setr(z, v & ~(1 << y), 0);
    else setr(z, v | (1 << y), 0);
    return 8;
  }
  // ---- DDCB / FDCB ----
  function execXYCB(idx) {
    const d = fetch(), op = fetch();
    const a = (getXY(idx) + (d < 128 ? d : d - 256)) & 0xffff; cpu.wz = a;
    const x = op >> 6, y = (op >> 3) & 7, z = op & 7;
    let v = rd(a), r;
    if (x === 1) { bit(y, v, a >> 8); return 20; }
    if (x === 0) r = rot(y, v); else if (x === 2) r = v & ~(1 << y); else r = v | (1 << y);
    wr(a, r);
    if (z !== 6) setr(z, r, 0);
    return 23;
  }
  // ---- ED prefix ----
  function execED() {
    incR();
    const op = fetch(), x = op >> 6, y = (op >> 3) & 7, z = op & 7, p = y >> 1, q = y & 1;
    if (x === 1) {
      switch (z) {
        case 0: { const bc = getBC(); const v = bus.inp(bc) & 255; cpu.wz = (bc + 1) & 0xffff; if (y !== 6) setr(y, v, 0); cpu.f = (cpu.f & CF) | sz53p[v]; return 12; }
        case 1: { const bc = getBC(); bus.out(bc, y === 6 ? 0 : getr(y, 0)); cpu.wz = (bc + 1) & 0xffff; return 12; }
        case 2: if (q === 0) sbc16(getRP(p, 0)); else adc16(getRP(p, 0)); return 15;
        case 3: { const nn = fetch16(); cpu.wz = (nn + 1) & 0xffff; if (q === 0) wr16(nn, getRP(p, 0)); else setRP(p, rd16(nn), 0); return 20; }
        case 4: { const v = cpu.a; cpu.a = 0; sub8(v); return 8; }
        case 5: cpu.pc = pop(); cpu.wz = cpu.pc; cpu.iff1 = cpu.iff2; return 14;
        case 6: cpu.im = [0, 0, 1, 2, 0, 0, 1, 2][y]; return 8;
        case 7:
          switch (y) {
            case 0: cpu.i = cpu.a; return 9;
            case 1: cpu.r = cpu.a; return 9;
            case 2: cpu.a = cpu.i; cpu.f = (cpu.f & CF) | sz53[cpu.a] | (cpu.iff2 ? P : 0); return 9;
            case 3: cpu.a = cpu.r; cpu.f = (cpu.f & CF) | sz53[cpu.a] | (cpu.iff2 ? P : 0); return 9;
            case 4: { const hl = getHL(), m = rd(hl); wr(hl, ((m >> 4) | (cpu.a << 4)) & 255); cpu.a = (cpu.a & 0xf0) | (m & 15); cpu.f = (cpu.f & CF) | sz53p[cpu.a]; cpu.wz = (hl + 1) & 0xffff; return 18; }
            case 5: { const hl = getHL(), m = rd(hl); wr(hl, ((m << 4) | (cpu.a & 15)) & 255); cpu.a = (cpu.a & 0xf0) | (m >> 4); cpu.f = (cpu.f & CF) | sz53p[cpu.a]; cpu.wz = (hl + 1) & 0xffff; return 18; }
            default: return 8;
          }
      }
    }
    if (x === 2 && z <= 3 && y >= 4) {
      const inc = (y & 1) ? -1 : 1, rep = y >= 6;
      if (z === 0) { // LDI/LDD/LDIR/LDDR
        const v = rd(getHL()); wr(getDE(), v);
        setHL((getHL() + inc) & 0xffff); setDE((getDE() + inc) & 0xffff); const bc = (getBC() - 1) & 0xffff; setBC(bc);
        const n = (v + cpu.a) & 255;
        cpu.f = (cpu.f & (S | Z | CF)) | (bc ? P : 0) | (n & X) | ((n << 4) & Y);
        if (rep && bc) { cpu.pc = (cpu.pc - 2) & 0xffff; cpu.wz = (cpu.pc + 1) & 0xffff; return 21; }
        return 16;
      }
      if (z === 1) { // CPI/CPD/CPIR/CPDR
        const v = rd(getHL()), r = (cpu.a - v) & 255;
        setHL((getHL() + inc) & 0xffff); const bc = (getBC() - 1) & 0xffff; setBC(bc);
        cpu.wz = (cpu.wz + inc) & 0xffff;
        let f = (cpu.f & CF) | N | (sz53[r] & ~(Y | X)) | ((cpu.a ^ v ^ r) & H) | (bc ? P : 0);
        const n = (r - ((f & H) ? 1 : 0)) & 255; f |= (n & X) | ((n << 4) & Y); cpu.f = f;
        if (rep && bc && r) { cpu.pc = (cpu.pc - 2) & 0xffff; cpu.wz = (cpu.pc + 1) & 0xffff; return 21; }
        return 16;
      }
      if (z === 2) { // INI/IND/INIR/INDR
        const v = bus.inp(getBC()) & 255; wr(getHL(), v); setHL((getHL() + inc) & 0xffff);
        cpu.b = (cpu.b - 1) & 255; cpu.f = (sz53[cpu.b]) | N;
        if (rep && cpu.b) { cpu.pc = (cpu.pc - 2) & 0xffff; return 21; }
        return 16;
      }
      // OUTI/OUTD/OTIR/OTDR
      const v = rd(getHL()); cpu.b = (cpu.b - 1) & 255; bus.out(getBC(), v); setHL((getHL() + inc) & 0xffff);
      cpu.f = sz53[cpu.b] | N;
      if (rep && cpu.b) { cpu.pc = (cpu.pc - 2) & 0xffff; return 21; }
      return 16;
    }
    return 8; // NONI
  }

  // ---- main opcode table, idx selects HL/IX/IY ----
  function execMain(op, idx) {
    const x = op >> 6, y = (op >> 3) & 7, z = op & 7, p = y >> 1, q = y & 1;
    const ex = idx ? 4 : 0;
    if (x === 1) {
      if (op === 0x76) { cpu.halted = 1; cpu.pc = (cpu.pc - 1) & 0xffff; return 4; }
      if (z === 6) { const a = memAddr(idx); setr(y, rd(a), 0); return 7 + (idx ? 12 : 0); }
      if (y === 6) { const a = memAddr(idx); wr(a, getr(z, 0)); return 7 + (idx ? 12 : 0); }
      setr(y, getr(z, idx), idx); return 4 + ex;
    }
    if (x === 2) {
      if (z === 6) { const a = memAddr(idx); alu(y, rd(a)); return 7 + (idx ? 12 : 0); }
      alu(y, getr(z, idx)); return 4 + ex;
    }
    if (x === 0) {
      switch (z) {
        case 0:
          switch (y) {
            case 0: return 4;
            case 1: { let t = cpu.a; cpu.a = cpu.a_; cpu.a_ = t; t = cpu.f; cpu.f = cpu.f_; cpu.f_ = t; return 4; }
            case 2: { const d = fetch(); cpu.b = (cpu.b - 1) & 255; if (cpu.b) { cpu.pc = (cpu.pc + (d < 128 ? d : d - 256)) & 0xffff; cpu.wz = cpu.pc; return 13; } return 8; }
            case 3: { const d = fetch(); cpu.pc = (cpu.pc + (d < 128 ? d : d - 256)) & 0xffff; cpu.wz = cpu.pc; return 12; }
            default: { const d = fetch(); if (cond(y - 4)) { cpu.pc = (cpu.pc + (d < 128 ? d : d - 256)) & 0xffff; cpu.wz = cpu.pc; return 12; } return 7; }
          }
        case 1:
          if (q === 0) { setRP(p, fetch16(), idx); return 10 + ex; }
          setXY(idx, add16(getXY(idx), getRP(p, idx))); return 11 + ex;
        case 2:
          switch (y) {
            case 0: wr(getBC(), cpu.a); cpu.wz = ((getBC() + 1) & 255) | (cpu.a << 8); return 7;
            case 1: cpu.a = rd(getBC()); cpu.wz = (getBC() + 1) & 0xffff; return 7;
            case 2: wr(getDE(), cpu.a); cpu.wz = ((getDE() + 1) & 255) | (cpu.a << 8); return 7;
            case 3: cpu.a = rd(getDE()); cpu.wz = (getDE() + 1) & 0xffff; return 7;
            case 4: { const nn = fetch16(); wr16(nn, getXY(idx)); cpu.wz = (nn + 1) & 0xffff; return 16 + ex; }
            case 5: { const nn = fetch16(); setXY(idx, rd16(nn)); cpu.wz = (nn + 1) & 0xffff; return 16 + ex; }
            case 6: { const nn = fetch16(); wr(nn, cpu.a); cpu.wz = ((nn + 1) & 255) | (cpu.a << 8); return 13; }
            default: { const nn = fetch16(); cpu.a = rd(nn); cpu.wz = (nn + 1) & 0xffff; return 13; }
          }
        case 3: if (q === 0) setRP(p, (getRP(p, idx) + 1) & 0xffff, idx); else setRP(p, (getRP(p, idx) - 1) & 0xffff, idx); return 6 + ex;
        case 4: if (y === 6) { const a = memAddr(idx); wr(a, inc8(rd(a))); return 11 + (idx ? 12 : 0); } setr(y, inc8(getr(y, idx)), idx); return 4 + ex;
        case 5: if (y === 6) { const a = memAddr(idx); wr(a, dec8(rd(a))); return 11 + (idx ? 12 : 0); } setr(y, dec8(getr(y, idx)), idx); return 4 + ex;
        case 6: if (y === 6) { const a = memAddr(idx); wr(a, fetch()); return 10 + (idx ? 9 : 0); } setr(y, fetch(), idx); return 7 + ex;
        default:
          switch (y) {
            case 0: { const c = cpu.a >> 7; cpu.a = ((cpu.a << 1) | c) & 255; cpu.f = (cpu.f & (S | Z | P)) | (cpu.a & (Y | X)) | c; return 4; }
            case 1: { const c = cpu.a & 1; cpu.a = (cpu.a >> 1) | (c << 7); cpu.f = (cpu.f & (S | Z | P)) | (cpu.a & (Y | X)) | c; return 4; }
            case 2: { const c = cpu.a >> 7; cpu.a = ((cpu.a << 1) | (cpu.f & 1)) & 255; cpu.f = (cpu.f & (S | Z | P)) | (cpu.a & (Y | X)) | c; return 4; }
            case 3: { const c = cpu.a & 1; cpu.a = (cpu.a >> 1) | ((cpu.f & 1) << 7); cpu.f = (cpu.f & (S | Z | P)) | (cpu.a & (Y | X)) | c; return 4; }
            case 4: daa(); return 4;
            case 5: cpu.a ^= 255; cpu.f = (cpu.f & (S | Z | P | CF)) | H | N | (cpu.a & (Y | X)); return 4;
            case 6: cpu.f = (cpu.f & (S | Z | P)) | CF | (cpu.a & (Y | X)); return 4;
            default: cpu.f = (cpu.f & (S | Z | P)) | ((cpu.f & CF) ? H : CF) | (cpu.a & (Y | X)); return 4;
          }
      }
    }
    // x === 3
    switch (z) {
      case 0: if (cond(y)) { cpu.pc = pop(); cpu.wz = cpu.pc; return 11; } return 5;
      case 1:
        if (q === 0) { const v = pop(); if (p === 3) setAF(v); else setRP(p, v, idx); return 10 + ex; }
        switch (p) {
          case 0: cpu.pc = pop(); cpu.wz = cpu.pc; return 10;
          case 1: { let t;
            t = cpu.b; cpu.b = cpu.b_; cpu.b_ = t; t = cpu.c; cpu.c = cpu.c_; cpu.c_ = t;
            t = cpu.d; cpu.d = cpu.d_; cpu.d_ = t; t = cpu.e; cpu.e = cpu.e_; cpu.e_ = t;
            t = cpu.h; cpu.h = cpu.h_; cpu.h_ = t; t = cpu.l; cpu.l = cpu.l_; cpu.l_ = t; return 4; }
          case 2: cpu.pc = getXY(idx); return 4 + ex;
          default: cpu.sp = getXY(idx); return 6 + ex;
        }
      case 2: { const nn = fetch16(); cpu.wz = nn; if (cond(y)) cpu.pc = nn; return 10; }
      case 3:
        switch (y) {
          case 0: cpu.pc = fetch16(); cpu.wz = cpu.pc; return 10;
          case 1: return execCB();
          case 2: { const n = fetch(); bus.out((cpu.a << 8) | n, cpu.a); cpu.wz = ((n + 1) & 255) | (cpu.a << 8); return 11; }
          case 3: { const n = fetch(); const port = (cpu.a << 8) | n; cpu.a = bus.inp(port) & 255; cpu.wz = (port + 1) & 0xffff; return 11; }
          case 4: { const v = rd16(cpu.sp); wr16(cpu.sp, getXY(idx)); setXY(idx, v); cpu.wz = v; return 19 + ex; }
          case 5: { const t = getDE(); setDE(getHL()); setHL(t); return 4; }
          case 6: cpu.iff1 = cpu.iff2 = 0; return 4;
          default: cpu.iff1 = cpu.iff2 = 1; cpu.eiDelay = 1; return 4;
        }
      case 4: { const nn = fetch16(); cpu.wz = nn; if (cond(y)) { push(cpu.pc); cpu.pc = nn; return 17; } return 10; }
      case 5:
        if (q === 0) { push(p === 3 ? getAF() : getRP(p, idx)); return 11 + ex; }
        switch (p) {
          case 0: { const nn = fetch16(); push(cpu.pc); cpu.pc = nn; cpu.wz = nn; return 17; }
          case 1: return 4 + execIndex(1);
          case 2: return execED();
          default: return 4 + execIndex(2);
        }
      case 6: alu(y, fetch()); return 7;
      default: push(cpu.pc); cpu.pc = y * 8; cpu.wz = cpu.pc; return 11;
    }
  }
  function execIndex(idx) {
    incR();
    const op = fetch();
    if (op === 0xcb) return execXYCB(idx);
    if (op === 0xdd || op === 0xfd || op === 0xed) { cpu.pc = (cpu.pc - 1) & 0xffff; return 0; }
    // EX DE,HL and EXX are unaffected by the prefix
    if (op === 0xeb || op === 0xd9) return execMain(op, 0);
    return execMain(op, idx);
  }

  cpu.step = function () {
    const d = cpu.eiDelay;
    let t;
    if (cpu.halted) { incR(); t = 4; }
    else { incR(); t = execMain(fetch(), 0); }
    if (d) cpu.eiDelay = 0;
    return t;
  };
  // Accept a maskable interrupt (IM 1 / IM 2 with 0xFF on the bus). Returns T-states or 0.
  cpu.interrupt = function () {
    if (!cpu.iff1 || cpu.eiDelay) return 0;
    if (cpu.halted) { cpu.halted = 0; cpu.pc = (cpu.pc + 1) & 0xffff; }
    cpu.iff1 = cpu.iff2 = 0; incR();
    push(cpu.pc);
    if (cpu.im === 2) { cpu.pc = rd16((cpu.i << 8) | 0xff); cpu.wz = cpu.pc; return 19; }
    cpu.pc = 0x38; cpu.wz = cpu.pc; return 13;
  };
  return cpu;
}
if (typeof module !== 'undefined') module.exports = { Z80 };
