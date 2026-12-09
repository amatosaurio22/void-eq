// VOID EQ — motor de audio (port de Sources/VoidEQ/DSP.swift).
// Corre dentro de un AudioWorklet; también se puede importar desde Node para probarlo offline.
// Mundo: +X derecha, +Y arriba, -Z frente. El oyente está en el origen.

export const BANDS = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
export const BAND_RANGES = {
  full: [100, 20000], sub: [20, 100], woofer: [100, 500], mid: [500, 3000], tweeter: [3000, 20000],
};
export const MAX_SOURCES = 8;
const TAPS = 8;            // piso, techo, 4 paredes + 2 micro-rebotes de techo bombé
const RING = 8192;         // anillo de reflexiones por fuente
const FDN = 8192;          // largo máximo de cada línea de la cola
const SRC_DELAY = 256;     // anillo de ITD por fuente
const CF = 2048;           // anillo de crossfeed / parlantes virtuales
const Q = 1.41;

const IDENTITY = { b0: 1, b1: 0, b2: 0, a1: 0, a2: 0 };

/** Biquads RBJ: shelving en 31 Hz y 16 kHz, peaking en el resto. */
export function eqCoeffs(band, gain, sr) {
  if (Math.abs(gain) < 0.01) return IDENTITY;
  const f = Math.min(BANDS[band], sr * 0.45);
  const A = Math.pow(10, gain / 40);
  const w0 = 2 * Math.PI * f / sr;
  const cw = Math.cos(w0), sw = Math.sin(w0);
  let b0, b1, b2, a0, a1, a2;
  if (band === 0 || band === BANDS.length - 1) {
    const alpha = sw / 2 * Math.SQRT2;
    const sA = 2 * Math.sqrt(A) * alpha;
    if (band === 0) {
      b0 = A * ((A + 1) - (A - 1) * cw + sA);
      b1 = 2 * A * ((A - 1) - (A + 1) * cw);
      b2 = A * ((A + 1) - (A - 1) * cw - sA);
      a0 = (A + 1) + (A - 1) * cw + sA;
      a1 = -2 * ((A - 1) + (A + 1) * cw);
      a2 = (A + 1) + (A - 1) * cw - sA;
    } else {
      b0 = A * ((A + 1) + (A - 1) * cw + sA);
      b1 = -2 * A * ((A - 1) + (A + 1) * cw);
      b2 = A * ((A + 1) + (A - 1) * cw - sA);
      a0 = (A + 1) - (A - 1) * cw + sA;
      a1 = 2 * ((A - 1) - (A + 1) * cw);
      a2 = (A + 1) - (A - 1) * cw - sA;
    }
  } else {
    const alpha = sw / (2 * Q);
    b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A;
    a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A;
  }
  return { b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0 };
}

function responseDB(k, f, sr) {
  const w = 2 * Math.PI * f / sr;
  const c1 = Math.cos(w), s1 = Math.sin(w), c2 = Math.cos(2 * w), s2 = Math.sin(2 * w);
  const nr = k.b0 + k.b1 * c1 + k.b2 * c2, ni = -(k.b1 * s1 + k.b2 * s2);
  const dr = 1 + k.a1 * c1 + k.a2 * c2, di = -(k.a1 * s1 + k.a2 * s2);
  return 10 * Math.log10(Math.max(1e-12, (nr * nr + ni * ni) / Math.max(1e-12, dr * dr + di * di)));
}

/** Respuesta total del EQ en dB (para dibujar la curva). */
export function eqResponseDB(gains, f, sr = 48000) {
  let t = 0;
  for (let b = 0; b < BANDS.length; b++) t += responseDB(eqCoeffs(b, gains[b] || 0, sr), f, sr);
  return t;
}

/** Preamp automático: baja la entrada en el pico de la curva para que ningún boost sature. */
export function preampDB(gains, sr = 48000) {
  const upper = Math.max(20, Math.min(20000, sr * 0.49));
  let peak = 0;
  for (let s = 0; s <= 128; s++) peak = Math.max(peak, eqResponseDB(gains, 20 * Math.pow(upper / 20, s / 128), sr));
  return -Math.max(0, peak);
}

function xover(f, sr, highPass) {
  f = Math.max(20, Math.min(f, sr * 0.45));
  const w0 = 2 * Math.PI * f / sr, c = Math.cos(w0), s = Math.sin(w0), alpha = s / (2 * Math.SQRT1_2);
  const inv = 1 / (1 + alpha);
  return highPass
    ? { b0: (1 + c) * 0.5 * inv, b1: -(1 + c) * inv, b2: (1 + c) * 0.5 * inv, a1: -2 * c * inv, a2: (1 - alpha) * inv }
    : { b0: (1 - c) * 0.5 * inv, b1: (1 - c) * inv, b2: (1 - c) * 0.5 * inv, a1: -2 * c * inv, a2: (1 - alpha) * inv };
}

/** Sala mínima de 5 × 6 m que crece para que entren todos los parlantes (oído a 1.1 m del piso). */
export function roomGeometry(room, speakers) {
  let maxX = 2.5, maxZ = 3.0;
  for (const sp of speakers) {
    const az = sp.az * Math.PI / 180, el = sp.el * Math.PI / 180;
    maxX = Math.max(maxX, Math.abs(sp.dist * Math.sin(az) * Math.cos(el)) + 0.6);
    maxZ = Math.max(maxZ, Math.abs(sp.dist * Math.cos(az) * Math.cos(el)) + 0.6);
  }
  return { W: maxX, L: maxZ, floorY: -1.1, ceilY: room.height - 1.1 };
}

/** Ganancias (ILD equal-power) y demoras (ITD) de cada oído para una dirección. */
function feeds(az, el, treble, maxITD) {
  const pan = Math.sin(az);
  const h = treble ? 1 + 0.18 * Math.sin(el) : 1;
  return {
    gl: Math.sqrt(Math.max(0, (1 - pan) * 0.5)) * h,
    gr: Math.sqrt(Math.max(0, (1 + pan) * 0.5)) * h,
    dl: Math.max(0, pan) * maxITD,
    dr: Math.max(0, -pan) * maxITD,
  };
}

export class VoidDSP {
  constructor(sampleRate) {
    this.sr = sampleRate;
    const S = MAX_SOURCES;
    this.eqZ = new Float64Array(BANDS.length * 4);
    this.eq = Array.from({ length: BANDS.length }, () => IDENTITY);
    this.cfL = new Float32Array(CF); this.cfR = new Float32Array(CF);
    this.rgL = new Float32Array(CF); this.rgR = new Float32Array(CF);
    this.w = 0; this.lpL = 0; this.lpR = 0;
    // Fuentes de la escena
    // gl/gr/dl/dr/gain son el objetivo; x0 → x1 es el tramo que suena en el bloque actual
    // (ganancia L, ganancia R, demora L, demora R, nivel). Al mover un parlante el sonido
    // se desliza en ~50 ms hacia el objetivo nuevo, sin saltos (eso hacía chasquidos).
    this.src = Array.from({ length: S }, () => ({
      active: false, fresh: true, ch: 0, hp: null, lp: null, gain: 0,
      gl: 0, gr: 0, dl: 0, dr: 0, x0: new Float64Array(5), x1: new Float64Array(5),
    }));
    this.srcState = new Float64Array(S * 8);
    this.srcBuf = new Float32Array(S * SRC_DELAY);
    this.srcW = 0;
    // Sala
    this.taps = Array.from({ length: S * TAPS }, () => ({
      active: false, fresh: true, dl: 1, dr: 1, gl: 0, gr: 0, a: 0,
      x0: new Float64Array(4), x1: new Float64Array(4),
    }));
    this.tapLP = new Float32Array(S * TAPS * 2);
    this.ring = new Float32Array(S * RING);
    this.roomScratch = new Float32Array(S);
    this.ringW = 0;
    this.fdn = new Float32Array(4 * FDN);
    this.fdnW = 0;
    // Demoras y realimentación de la cola: objetivo (fdnD/fdnG) y valor actual que se desliza
    // (fdnDc/fdnGc). La sala crece con los parlantes, así que al moverlos cambian las demoras.
    this.fdnD = new Float64Array([1, 1, 1, 1]); this.fdnG = new Float64Array(4); this.fdnA = 0;
    this.fdnDc = new Float64Array([1, 1, 1, 1]); this.fdnGc = new Float64Array(4); this.fdnFresh = true;
    this.fdnZ = new Float64Array(4); this.fdnO = new Float64Array(4);
    this.roomL = 0; this.roomR = 0;
    this.tailGain = 0;
    this.roomOn = false;
    this.peakOut = 0;
    this.setParams({});
  }

  setParams(p) {
    const sr = this.sr;
    const P = this.p = {
      bypass: !!p.bypass, eqOn: p.eqOn ?? true, gains: p.gains ?? new Array(10).fill(0),
      spatialOn: p.spatialOn ?? true, width: Math.max(0, Math.min(2, p.width ?? 1)),
      crossfeed: Math.max(0, Math.min(1, p.crossfeed ?? 0.3)),
      sceneOn: !!p.sceneOn, speakers: p.speakers ?? [],
      room: { enabled: true, height: 2.7, vaulted: false, carpet: true, furnished: true, mixDB: -14, ...(p.room ?? {}) },
    };
    this.pre = P.eqOn ? Math.pow(10, preampDB(P.gains, sr) / 20) : 1;
    this.eq = P.gains.map((g, b) => eqCoeffs(b, P.eqOn ? g : 0, sr));
    this.cfA = 1 - Math.exp(-2 * Math.PI * 700 / sr);
    this.cfDelay = Math.max(1, Math.round(0.0003 * sr));
    const maxITD = this.maxITD = 0.00065 * sr;

    // Parlantes virtuales estéreo (modo sin escena): ±30° escalados por el ancho.
    const fl = feeds(-30 * Math.PI / 180 * P.width, 0, false, maxITD);
    const fr = feeds(30 * Math.PI / 180 * P.width, 0, false, maxITD);
    const sl = Math.max(0.001, fl.gl + fr.gl), sr2 = Math.max(0.001, fl.gr + fr.gr);
    this.vs = { ll: fl.gl / sl, lr: fl.gr / sr2, rl: fr.gl / sl, rr: fr.gr / sr2,
                lDl: fl.dl, lDr: fl.dr, rDl: fr.dl, rDr: fr.dr };

    // Escena: crossover, ganancia por distancia y normalización de energía.
    const prepared = [];
    for (let i = 0; i < MAX_SOURCES; i++) {
      const sp = P.speakers[i];
      const s = this.src[i];
      if (!sp || sp.muted) { s.active = false; prepared.push(null); continue; }
      const [lo, hi] = BAND_RANGES[sp.band] ?? BAND_RANGES.full;
      const dist = Math.max(0.5, Math.min(3, sp.dist));
      const wasActive = s.active;
      s.active = true;
      s.ch = sp.channel === 'L' ? 1 : sp.channel === 'R' ? 2 : 0;
      s.lo = lo; s.hi = hi;
      s.hp = lo > 20.5 ? xover(lo, sr, true) : null;
      s.lp = hi < sr * 0.44 ? xover(hi, sr, false) : null;
      s.gain = Math.min(4, Math.pow(10, sp.gainDB / 20)) * Math.min(1, 1.2 / dist);
      s.az = Math.max(-Math.PI, Math.min(Math.PI, sp.az * Math.PI / 180 * P.width));
      s.el = sp.el * Math.PI / 180;
      s.dist = dist;
      const f = feeds(s.az, s.el, sp.band === 'tweeter', maxITD);
      s.gl = f.gl; s.gr = f.gr; s.dl = f.dl; s.dr = f.dr;
      if (!wasActive) s.fresh = true;
      prepared.push(s);
    }
    let eL = 0, eR = 0;
    const full = Math.log2(1000);
    for (const s of prepared) {
      if (!s) continue;
      const e = s.gain * s.gain * Math.log2(s.hi / s.lo) / full;
      if (s.ch !== 2) eL += s.ch === 0 ? e * 0.5 : e;
      if (s.ch !== 1) eR += s.ch === 0 ? e * 0.5 : e;
    }
    const norm = 1 / Math.sqrt(Math.max(1, eL, eR));
    for (const s of prepared) if (s) s.gain *= norm;

    this.prepareRoom(P, prepared);
  }

  /** Fuentes imagen (6 superficies + 2 micro-rebotes si es bombé) y parámetros de la cola FDN. */
  prepareRoom(P, prepared) {
    const sr = this.sr, room = P.room, c = 343;
    const on = P.sceneOn && room.enabled;
    if (on && !this.roomOn) { this.tapLP.fill(0); this.fdn.fill(0); this.fdnZ.fill(0); this.fdnFresh = true; }
    const wasOn = this.roomOn;
    this.roomOn = on;
    for (const t of this.taps) { if (!t.active || !wasOn) t.fresh = true; t.active = false; }
    if (!on) return;
    const g = roomGeometry(room, P.speakers.filter(s => s && !s.muted));
    const W = g.W, L = g.L, floorY = g.floorY, ceilY = Math.max(0.4, g.ceilY);
    const mix = Math.pow(10, room.mixDB / 20) * 2.6;
    const lpA = fc => Math.exp(-2 * Math.PI * Math.min(fc, sr * 0.45) / sr);
    const maxDelay = RING - 8;

    prepared.forEach((s, i) => {
      if (!s) return;
      let sx = s.dist * Math.sin(s.az) * Math.cos(s.el), sy = s.dist * Math.sin(s.el), sz = -s.dist * Math.cos(s.az) * Math.cos(s.el);
      sx = Math.max(-W + 0.05, Math.min(W - 0.05, sx));
      sz = Math.max(-L + 0.05, Math.min(L - 0.05, sz));
      sy = Math.max(floorY + 0.05, Math.min(ceilY - 0.05, sy));
      const direct = Math.max(0.3, Math.hypot(sx, sy, sz));
      const ceilPlane = room.vaulted ? ceilY + 0.6 : ceilY;
      const wallG = 0.62, wallFc = 9000;
      const sideG = room.furnished ? wallG * 0.63 : wallG, sideFc = room.furnished ? 3500 : wallFc;
      const ceilG = room.vaulted ? 0.5 : 0.6, ceilFc = room.vaulted ? 6000 : 8000;
      // [x, y, z, ganancia, fc, demora extra (s), desvío de azimut]
      const images = [
        [sx, 2 * floorY - sy, sz, room.carpet ? 0.42 : 0.7, room.carpet ? 1400 : 11000, 0, 0],
        [sx, 2 * ceilPlane - sy, sz, ceilG, ceilFc, 0, 0],
        [-2 * W - sx, sy, sz, sideG, sideFc, 0, 0],
        [2 * W - sx, sy, sz, sideG, sideFc, 0, 0],
        [sx, sy, -2 * L - sz, room.furnished ? wallG * 0.89 : wallG, room.furnished ? 6000 : wallFc, 0, 0],
        [sx, sy, 2 * L - sz, sideG, sideFc, 0, 0],
      ];
      if (room.vaulted) {
        images.push([sx, 2 * ceilPlane - sy, sz, ceilG * 0.6, 5000, 0.0023, 0.44]);
        images.push([sx, 2 * ceilPlane - sy, sz, ceilG * 0.4, 4000, 0.0047, -0.44]);
      }
      images.forEach(([x, y, z, gs, fc, extra, dAz], k) => {
        const dist = Math.hypot(x, y, z);
        const delay = Math.min(maxDelay, Math.max(1, ((dist - direct) / c + extra) * sr));
        const az = Math.atan2(x, -z) + dAz, el = Math.asin(Math.max(-1, Math.min(1, y / Math.max(0.001, dist))));
        const f = feeds(az, el, false, this.maxITD);
        const gain = mix * gs * direct / Math.max(direct, dist);
        const t = this.taps[i * TAPS + k];
        t.active = true; t.a = lpA(fc);
        t.gl = gain * f.gl; t.gr = gain * f.gr;
        t.dl = delay + f.dl; t.dr = delay + f.dr;
      });
    });

    const area = (2 * W) * (2 * L);
    let rt60 = 0.42 + 0.09 * (ceilY - floorY - 2.7);
    if (room.vaulted) rt60 += 0.12;
    if (room.carpet) rt60 -= 0.08;
    if (room.furnished) rt60 -= 0.14;
    rt60 += (area / 30 - 1) * 0.1;
    rt60 = Math.max(0.18, Math.min(1.0, rt60));
    const scale = Math.sqrt(Math.max(0.6, area / 30));
    [29.7, 37.1, 41.1, 43.7].forEach((ms, j) => {
      this.fdnD[j] = Math.floor(Math.min(FDN - 8, Math.max(64, ms * scale * sr / 1000)));
      this.fdnG[j] = Math.pow(10, -3 * this.fdnD[j] / (rt60 * sr));
    });
    this.fdnA = lpA((room.furnished ? 3500 : 6000) * (room.carpet ? 0.8 : 1));
    this.tailGain = mix * 0.35;
    this.rt60 = rt60;
  }

  /** Procesa n muestras. inR puede ser igual a inL (mono). */
  process(inL, inR, outL, outR, n) {
    const P = this.p;
    if (P.bypass) { outL.set(inL.subarray(0, n)); outR.set(inR.subarray(0, n)); return; }
    const eq = this.eq, z = this.eqZ, nb = BANDS.length;
    const cfL = this.cfL, cfR = this.cfR, rgL = this.rgL, rgR = this.rgR, mask = CF - 1;
    const cross = P.crossfeed, width = P.width, cfA = this.cfA, cfDelay = this.cfDelay;
    const scene = P.sceneOn, roomOn = this.roomOn, vs = this.vs;
    const src = this.src, sb = this.srcBuf;
    if (P.spatialOn && scene) this.glide(n);
    let peak = this.peakOut * 0.9;

    const readFrac = (buf, delay) => {
      const d = delay | 0, fr = delay - d;
      const a = buf[(this.w - d) & mask], b = buf[(this.w - d - 1) & mask];
      return a + (b - a) * fr;
    };

    for (let i = 0; i < n; i++) {
      let l = inL[i] * this.pre, r = inR[i] * this.pre;
      if (P.eqOn) {
        for (let b = 0; b < nb; b++) {
          const c = eq[b], zi = b * 4;
          const yl = c.b0 * l + z[zi];
          z[zi] = c.b1 * l - c.a1 * yl + z[zi + 1];
          z[zi + 1] = c.b2 * l - c.a2 * yl;
          l = yl;
          const yr = c.b0 * r + z[zi + 2];
          z[zi + 2] = c.b1 * r - c.a1 * yr + z[zi + 3];
          z[zi + 3] = c.b2 * r - c.a2 * yr;
          r = yr;
        }
      }
      if (P.spatialOn) {
        // Crossfeed: el oído opuesto recibe una versión filtrada y retrasada.
        this.lpL += cfA * (l - this.lpL); this.lpR += cfA * (r - this.lpR);
        cfL[this.w] = this.lpL; cfR[this.w] = this.lpR;
        if (cross > 0.001) {
          const rd = (this.w - cfDelay) & mask, norm = 1 / (1 + cross * 0.5);
          const nl = (l + cross * cfR[rd]) * norm, nr = (r + cross * cfL[rd]) * norm;
          l = nl; r = nr;
        }
        // Ancho (mid/side)
        const m = (l + r) * 0.5, sd = (l - r) * 0.5 * width;
        l = m + sd; r = m - sd;
        rgL[this.w] = l; rgR[this.w] = r;

        if (scene) {
          const mono = (l + r) * 0.5, inLs = l, inRs = r;
          const t = i / n;
          let sL = 0, sR = 0;
          const sw = this.srcW;
          for (let si = 0; si < MAX_SOURCES; si++) {
            const s = src[si];
            this.roomScratch[si] = 0;
            if (!s.active) continue;
            let x = s.ch === 1 ? inLs : s.ch === 2 ? inRs : mono;
            const o = si * 8;
            if (s.hp) { x = this.bq(x, s.hp, o); x = this.bq(x, s.hp, o + 2); }
            if (s.lp) { x = this.bq(x, s.lp, o + 4); x = this.bq(x, s.lp, o + 6); }
            const base = si * SRC_DELAY;
            sb[base + sw] = x;
            const a0 = s.x0, a1 = s.x1;
            const gl = a0[0] + (a1[0] - a0[0]) * t, gr = a0[1] + (a1[1] - a0[1]) * t;
            const dl = a0[2] + (a1[2] - a0[2]) * t, dr = a0[3] + (a1[3] - a0[3]) * t;
            const g = a0[4] + (a1[4] - a0[4]) * t;
            sL += this.readSrc(base, sw, dl) * g * gl;
            sR += this.readSrc(base, sw, dr) * g * gr;
            this.roomScratch[si] = x * g;
          }
          this.srcW = (sw + 1) & (SRC_DELAY - 1);
          if (roomOn) { this.processRoom(t); sL += this.roomL; sR += this.roomR; }
          l = sL; r = sR;
        } else {
          // Dos parlantes virtuales a ±30° con nivel y demora interaural.
          const lNear = readFrac(rgL, vs.lDl), lFar = readFrac(rgL, vs.lDr);
          const rNear = readFrac(rgR, vs.rDl), rFar = readFrac(rgR, vs.rDr);
          l = lNear * vs.ll + rNear * vs.rl;
          r = lFar * vs.lr + rFar * vs.rr;
        }
      }
      this.w = (this.w + 1) & mask;
      l = softClip(l); r = softClip(r);
      outL[i] = l; outR[i] = r;
      const a = Math.max(Math.abs(l), Math.abs(r));
      if (a > peak) peak = a;
    }
    this.peakOut = peak;
  }

  /** Avanza cada fuente y cada reflexión ~50 ms hacia su objetivo (una vez por bloque). */
  glide(n) {
    const k = Math.min(1, n / (0.05 * this.sr));
    for (const s of this.src) {
      if (!s.active) continue;
      const a0 = s.x0, a1 = s.x1;
      if (s.fresh) { a1[0] = s.gl; a1[1] = s.gr; a1[2] = s.dl; a1[3] = s.dr; a1[4] = s.gain; s.fresh = false; }
      a0.set(a1);
      a1[0] += (s.gl - a1[0]) * k; a1[1] += (s.gr - a1[1]) * k;
      a1[2] += (s.dl - a1[2]) * k; a1[3] += (s.dr - a1[3]) * k;
      a1[4] += (s.gain - a1[4]) * k;
    }
    if (!this.roomOn) return;
    const Dc = this.fdnDc, Gc = this.fdnGc;
    if (this.fdnFresh) { Dc.set(this.fdnD); Gc.set(this.fdnG); this.fdnFresh = false; }
    // La cola es difusa: se adapta más lento (~300 ms) para no ensuciar la realimentación.
    const kt = Math.min(1, n / (0.3 * this.sr));
    for (let j = 0; j < 4; j++) {
      Dc[j] += (this.fdnD[j] - Dc[j]) * kt;
      Gc[j] += (this.fdnG[j] - Gc[j]) * kt;
    }
    for (const t of this.taps) {
      if (!t.active) continue;
      const a0 = t.x0, a1 = t.x1;
      if (t.fresh) { a1[0] = t.gl; a1[1] = t.gr; a1[2] = t.dl; a1[3] = t.dr; t.fresh = false; }
      a0.set(a1);
      a1[0] += (t.gl - a1[0]) * k; a1[1] += (t.gr - a1[1]) * k;
      a1[2] += (t.dl - a1[2]) * k; a1[3] += (t.dr - a1[3]) * k;
    }
  }

  bq(x, c, o) {
    const st = this.srcState;
    const y = c.b0 * x + st[o];
    st[o] = c.b1 * x - c.a1 * y + st[o + 1];
    st[o + 1] = c.b2 * x - c.a2 * y;
    return y;
  }

  readSrc(base, write, delay) {
    const d = Math.max(0, Math.min(SRC_DELAY - 2, delay));
    const whole = d | 0, fr = d - whole;
    const a = this.srcBuf[base + ((write - whole) & (SRC_DELAY - 1))];
    const b = this.srcBuf[base + ((write - whole - 1) & (SRC_DELAY - 1))];
    return a + (b - a) * fr;
  }

  /** Reflexiones tempranas (taps de fuentes imagen) + cola difusa FDN 4×4 Householder. */
  processRoom(tt) {
    const ring = this.ring, w = this.ringW, rm = RING - 1;
    let tailIn = 0;
    for (let si = 0; si < MAX_SOURCES; si++) {
      const x = this.roomScratch[si];
      ring[si * RING + w] = x;
      tailIn += x;
    }
    let outL = 0, outR = 0;
    const lp = this.tapLP;
    for (let k = 0; k < this.taps.length; k++) {
      const t = this.taps[k];
      if (!t.active) continue;
      const base = ((k / TAPS) | 0) * RING;
      const x0 = t.x0, x1 = t.x1;
      const tdl = x0[2] + (x1[2] - x0[2]) * tt, tdr = x0[3] + (x1[3] - x0[3]) * tt;
      let d = tdl | 0, fr = tdl - d;
      let a = ring[base + ((w - d) & rm)], b = ring[base + ((w - d - 1) & rm)];
      const xl = a + (b - a) * fr;
      d = tdr | 0; fr = tdr - d;
      a = ring[base + ((w - d) & rm)]; b = ring[base + ((w - d - 1) & rm)];
      const xr = a + (b - a) * fr;
      const kk = 1 - t.a;
      lp[k * 2] += kk * (xl - lp[k * 2]);
      lp[k * 2 + 1] += kk * (xr - lp[k * 2 + 1]);
      outL += lp[k * 2] * (x0[0] + (x1[0] - x0[0]) * tt);
      outR += lp[k * 2 + 1] * (x0[1] + (x1[1] - x0[1]) * tt);
    }
    this.ringW = (w + 1) & rm;

    const f = this.fdn, fm = FDN - 1, fw = this.fdnW, D = this.fdnDc, Z = this.fdnZ, G = this.fdnGc, A = 1 - this.fdnA;
    const o = this.fdnO;
    for (let j = 0; j < 4; j++) {
      const dj = D[j], di = dj | 0, fr = dj - di, off = j * FDN;
      const a = f[off + ((fw - di) & fm)], b = f[off + ((fw - di - 1) & fm)];
      o[j] = a + (b - a) * fr;
    }
    for (let j = 0; j < 4; j++) { Z[j] += A * (o[j] - Z[j]); o[j] = Z[j]; }
    const half = (o[0] + o[1] + o[2] + o[3]) * 0.5, inp = tailIn * 0.5;
    f[fw] = inp + (o[0] - half) * G[0];
    f[FDN + fw] = -inp + (o[1] - half) * G[1];
    f[2 * FDN + fw] = inp + (o[2] - half) * G[2];
    f[3 * FDN + fw] = -inp + (o[3] - half) * G[3];
    this.fdnW = (fw + 1) & fm;
    outL += (o[0] + o[2]) * this.tailGain;
    outR += (o[1] + o[3]) * this.tailGain;
    this.roomL = outL; this.roomR = outR;
  }
}

function softClip(x) {
  const a = Math.abs(x);
  if (a <= 0.85) return x;
  const y = 0.85 + 0.15 * Math.tanh((a - 0.85) / 0.15);
  return x < 0 ? -y : y;
}
