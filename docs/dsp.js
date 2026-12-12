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

/** Sala del ancho × largo elegido que crece si algún parlante quedaría afuera (oído a 1.1 m del piso). */
export function roomGeometry(room, speakers) {
  const askedX = (room.width ?? 5) / 2, askedZ = (room.length ?? 6) / 2;
  let maxX = askedX, maxZ = askedZ;
  for (const sp of speakers) {
    const az = sp.az * Math.PI / 180, el = sp.el * Math.PI / 180;
    maxX = Math.max(maxX, Math.abs(sp.dist * Math.sin(az) * Math.cos(el)) + 0.6);
    maxZ = Math.max(maxZ, Math.abs(sp.dist * Math.cos(az) * Math.cos(el)) + 0.6);
  }
  return { W: maxX, L: maxZ, floorY: -1.1, ceilY: room.height - 1.1, grown: maxX > askedX + 0.01 || maxZ > askedZ + 0.01 };
}

/** Eje del parlante (vector unitario): apunta al oyente y gira `aim` en planta. */
export function speakerAxis(az, el, aim) {
  return [-Math.sin(az + aim) * Math.cos(el), -Math.sin(el), Math.cos(az + aim) * Math.cos(el)];
}

/** Ganancia de agudos fuera de eje: ((1 + cos θ)/2)^beam. */
export function directivity(cosT, beam) {
  if (!(beam > 0)) return 1;
  return Math.max(0.06, Math.pow(Math.max(0, (1 + Math.max(-1, Math.min(1, cosT))) / 2), beam));
}

/** Biquads RBJ de un filtro de AutoEq (PK / LSC / HSC). */
export function peqCoeffs(f, sr) {
  const A = Math.pow(10, f.gain / 40), w0 = 2 * Math.PI * Math.min(f.fc, sr * 0.45) / sr;
  const al = Math.sin(w0) / (2 * f.q), c = Math.cos(w0);
  let b0, b1, b2, a0, a1, a2;
  if (f.type === 'LSC' || f.type === 'HSC') {
    const s = 2 * Math.sqrt(A) * al, sg = f.type === 'LSC' ? 1 : -1;
    b0 = A * ((A + 1) - sg * (A - 1) * c + s); b1 = sg * 2 * A * ((A - 1) - sg * (A + 1) * c); b2 = A * ((A + 1) - sg * (A - 1) * c - s);
    a0 = (A + 1) + sg * (A - 1) * c + s; a1 = -sg * 2 * ((A - 1) + sg * (A + 1) * c); a2 = (A + 1) + sg * (A - 1) * c - s;
  } else {
    b0 = 1 + al * A; b1 = -2 * c; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * c; a2 = 1 - al / A;
  }
  return { b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0 };
}

/** Lee el archivo ParametricEQ de AutoEq. */
export function parseAutoEq(text) {
  let preamp = 0;
  const filters = [];
  for (const line of text.split('\n')) {
    const t = line.trim().split(/\s+/);
    if (t[0] === 'Preamp:') { preamp = parseFloat(t[1]) || 0; continue; }
    if (t.length < 12 || t[2] !== 'ON') continue;
    const at = k => parseFloat(t[t.indexOf(k) + 1]);
    filters.push({ type: t[3], fc: at('Fc'), gain: at('Gain'), q: at('Q') });
  }
  return filters.length ? { preamp, filters } : null;
}

/** HRTF de SADIE II en el formato "VQHR" de la app (Float16, coeficientes en orden normal).
 *  Devuelve los filtros al revés en Float32 (para un producto punto con la historia). */
export function parseHRTF(buf) {
  const dv = new DataView(buf);
  if (dv.getUint32(0, true) !== 0x52485156 || dv.getUint32(4, true) !== 1) return null;
  const taps = dv.getUint32(8, true), nAz = dv.getUint32(12, true), nEl = dv.getUint32(16, true);
  const azStep = dv.getFloat32(20, true), elMin = dv.getFloat32(24, true), elStep = dv.getFloat32(28, true);
  const filters = nEl * nAz * 2, data = new Float32Array(filters * taps);
  const half = h => {
    const s = h & 0x8000 ? -1 : 1, e = (h >> 10) & 31, m = h & 1023;
    return e === 0 ? s * m * 2 ** -24 : e === 31 ? (m ? NaN : s * Infinity) : s * (1 + m / 1024) * 2 ** (e - 15);
  };
  for (let f = 0; f < filters; f++)
    for (let k = 0; k < taps; k++) data[f * taps + (taps - 1 - k)] = half(dv.getUint16(32 + (f * taps + k) * 2, true));
  return { taps, nAz, nEl, azStep, elMin, elStep, data };
}

/** Filtro de los dos oídos para una dirección (radianes), interpolando las 4 más cercanas. */
function hrtfFill(h, azimuth, elevation, out, o) {
  let az = azimuth * 180 / Math.PI % 360; if (az < 0) az += 360;
  const el = Math.max(h.elMin, Math.min(h.elMin + h.elStep * (h.nEl - 1), elevation * 180 / Math.PI));
  const fa = az / h.azStep, fe = (el - h.elMin) / h.elStep;
  const a0 = Math.floor(fa) % h.nAz, a1 = (a0 + 1) % h.nAz;
  const e0 = Math.min(h.nEl - 1, Math.floor(fe)), e1 = Math.min(h.nEl - 1, e0 + 1);
  const ta = fa - Math.floor(fa), te = fe - e0;
  const w00 = (1 - ta) * (1 - te), w01 = ta * (1 - te), w10 = (1 - ta) * te, w11 = ta * te;
  const n = 2 * h.taps, d = h.data;
  const p00 = (e0 * h.nAz + a0) * n, p01 = (e0 * h.nAz + a1) * n, p10 = (e1 * h.nAz + a0) * n, p11 = (e1 * h.nAz + a1) * n;
  for (let k = 0; k < n; k++) out[o + k] = w00 * d[p00 + k] + w01 * d[p01 + k] + w10 * d[p10 + k] + w11 * d[p11 + k];
}

// Modelo de cabeza esférica (Brown y Duda, 1998) + pabellón de la oreja (igual que en la app de Mac):
// cada oído es un estante de primer orden que deja pasar los graves y multiplica los agudos por
// α(θ) = (1 + αmin/2) + (1 − αmin/2)·cos(θ/θmin·π), con θ el ángulo entre la fuente y ese oído.
// ITD de Woodworth (a/c)(φ + sin φ). Desde atrás la oreja tapa agudos (hasta −6 dB) y baja ~1.5 dB.
export const HEAD_RADIUS = 0.0875;
const A_MIN = 0.1, TH_MIN = 150 * Math.PI / 180;
const rawAlpha = th => (1 + A_MIN / 2) + (1 - A_MIN / 2) * Math.cos(th / TH_MIN * Math.PI);
const FRONT_ALPHA = rawAlpha(Math.PI / 2);
const alpha = th => Math.min(2, rawAlpha(th) / FRONT_ALPHA);
const broadband = a => Math.sqrt((1 + a * a) * 0.5);

// Al 100 % los cambios de tono por ángulo se suavizan (70 % del modelo, en dB); 200 % = 1.4×.
const SOFTNESS = 0.7;

/** Ganancias, demoras (ITD) y ganancia de agudos (al/ar) de cada oído para una dirección.
 *  `strength` (intensidad 3D, 0–2) escala sombra y espalda en dB y la ITD linealmente. */
function feeds(az, el, treble, maxITD, strength = 1) {
  const x = Math.max(-1, Math.min(1, Math.sin(az) * Math.cos(el)));
  const back = Math.max(0, -Math.cos(az) * Math.cos(el));
  const pinna = 1 - 0.5 * back;
  const s = Math.max(0, strength), k = SOFTNESS * s;
  const level = Math.SQRT1_2 * Math.pow(1 - 0.16 * back, k) * (treble ? 1 + 0.18 * Math.sin(el) : 1);
  const lat = Math.asin(x), itd = (lat + Math.sin(lat)) / (Math.PI / 2 + 1) * maxITD * s;
  const scaled = a => Math.max(0.03, Math.min(4, Math.pow(a, k)));
  return {
    gl: level, gr: level,
    dl: Math.max(0, itd), dr: Math.max(0, -itd),
    al: scaled(alpha(Math.acos(-x)) * pinna), ar: scaled(alpha(Math.acos(x)) * pinna),
  };
}

const VOICES = MAX_SOURCES + 2;   // voces HRTF: 8 fuentes + 2 parlantes estéreo
const HR = 512;                   // espacio por voz (2 oídos × hasta 256 coeficientes)
export const HRTF_GAIN = 0.82, HRTF_STEREO_GAIN = 0.55;

export class VoidDSP {
  constructor(sampleRate) {
    this.sr = sampleRate;
    const S = MAX_SOURCES;
    this.eqZ = new Float64Array(BANDS.length * 4);
    this.eq = Array.from({ length: BANDS.length }, () => IDENTITY);
    this.cfL = new Float32Array(CF); this.cfR = new Float32Array(CF);
    this.rgL = new Float32Array(CF); this.rgR = new Float32Array(CF);
    this.w = 0; this.lpL = 0; this.lpR = 0;
    // Fuentes de la escena. Objetivo (gl, gr, dl, dr, gain, al, ar, air) y tramo x0 → x1 que
    // suena en el bloque actual: al mover un parlante todo se desliza en ~50 ms, sin chasquidos.
    this.src = Array.from({ length: S }, () => ({
      active: false, fresh: true, ch: 0, hp: null, lp: null, gain: 0, air: 1,
      gl: 0, gr: 0, dl: 0, dr: 0, al: 1, ar: 1, x0: new Float64Array(8), x1: new Float64Array(8),
    }));
    this.airSt = new Float64Array(S);
    this.shelfSt = new Float64Array(S * 4 + 8);   // (x1, y1) por oído; los 8 últimos, parlantes estéreo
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
    this.fdnD = new Float64Array([1, 1, 1, 1]); this.fdnG = new Float64Array(4); this.fdnA = 0;
    this.fdnDc = new Float64Array([1, 1, 1, 1]); this.fdnGc = new Float64Array(4); this.fdnFresh = true;
    this.fdnZ = new Float64Array(4); this.fdnO = new Float64Array(4);
    this.roomL = 0; this.roomR = 0;
    this.tailGain = 0;
    this.roomOn = false;
    // Cola binaural: M/S con graves coherentes y 4 allpass de Schroeder.
    this.apBuf = new Float32Array(4 * 1024); this.apIdx = new Int32Array(4);
    const aps = sampleRate / 48000;
    this.apLen = [211, 467, 293, 571].map(x => Math.min(1023, Math.floor(x * aps)));
    this.tailLowA = 1 - Math.exp(-2 * Math.PI * 500 / sampleRate);
    this.tMLP = 0; this.tSLP = 0;
    // HRTF
    this.hrtf = null;
    this.hrCur = new Float32Array(VOICES * HR); this.hrPrev = new Float32Array(VOICES * HR);
    this.hrHist = new Float32Array(VOICES * HR); this.hrW = new Int32Array(VOICES);
    this.hrFade = new Uint8Array(VOICES); this.hrReady = new Uint8Array(VOICES);
    this.hrAz = new Float64Array(VOICES); this.hrEl = new Float64Array(VOICES); this.hrS = new Float64Array(VOICES);
    this.hrFront = null;
    this.stShelf = [1, 1, 1, 1];
    // Corrección de auriculares
    this.hp = []; this.hpPre = 1; this.hpSt = new Float64Array(16 * 4); this.hpFilters = null;
    // Limitador de salida
    this.limEnv = 0; this.limRel = Math.exp(-1 / (0.15 * sampleRate));
    this.peakOut = 0;
    this.setParams({});
  }

  /** Carga las HRTF (resultado de parseHRTF). */
  setHRTF(h) {
    this.hrtf = h;
    this.hrReady.fill(0);
    if (h) { this.hrFront = new Float32Array(2 * h.taps); hrtfFill(h, 0, 0, this.hrFront, 0); }
    if (this.p) this.setParams(this.raw);
  }

  setParams(p) {
    this.raw = p;
    const sr = this.sr;
    const P = this.p = {
      bypass: !!p.bypass, eqOn: p.eqOn ?? true, gains: p.gains ?? new Array(10).fill(0),
      spatialOn: p.spatialOn ?? true, width: Math.max(0, Math.min(2, p.width ?? 1)),
      crossfeed: Math.max(0, Math.min(1, p.crossfeed ?? 0.3)),
      strength: Math.max(0, Math.min(2, p.strength ?? 1)),
      sceneOn: !!p.sceneOn, speakers: p.speakers ?? [],
      room: { enabled: true, width: 5, length: 6, height: 2.7, vaulted: false, carpet: true, furnished: true,
              reflectivity: 0.5, mixDB: -14, ...(p.room ?? {}) },
      distanceCues: !!p.distanceCues, binauralTail: !!p.binauralTail, directivity: !!p.directivity,
      hrtf: !!p.hrtf && !!this.hrtf, headphoneEQ: !!p.headphoneEQ,
    };
    if (p.hpFilters) this.hpFilters = p.hpFilters;
    this.pre = P.eqOn ? Math.pow(10, preampDB(P.gains, sr) / 20) : 1;
    this.eq = P.gains.map((g, b) => eqCoeffs(b, P.eqOn ? g : 0, sr));
    this.cfA = 1 - Math.exp(-2 * Math.PI * 700 / sr);
    this.cfDelay = Math.max(1, Math.round(0.0003 * sr));
    const maxITD = this.maxITD = HEAD_RADIUS / 343 * (Math.PI / 2 + 1) * sr;   // Woodworth a 90°
    this.shTK = HEAD_RADIUS / (2 * 343) * 2 * sr;
    this.shInv = 1 / (1 + this.shTK);
    this.shA1 = (1 - this.shTK) * this.shInv;
    const hpOn = P.headphoneEQ && this.hpFilters;
    if (!!hpOn !== this.hp.length > 0) this.hpSt.fill(0);
    this.hp = hpOn ? this.hpFilters.filters.slice(0, 16).map(f => peqCoeffs(f, sr)) : [];
    this.hpPre = hpOn ? Math.pow(10, this.hpFilters.preamp / 20) : 1;
    if (P.hrtf !== this.hrtfOn) { this.hrReady.fill(0); this.hrHist.fill(0); }
    this.hrtfOn = P.hrtf;

    // Parlantes virtuales estéreo (modo sin escena): ±30° escalados por el ancho.
    const lAz = -30 * Math.PI / 180 * P.width, rAz = 30 * Math.PI / 180 * P.width;
    const fl = feeds(lAz, 0, false, maxITD, P.strength);
    const fr = feeds(rAz, 0, false, maxITD, P.strength);
    const sl = Math.max(0.001, fl.gl + fr.gl), sr2 = Math.max(0.001, fl.gr + fr.gr);
    this.vs = { ll: fl.gl / sl, lr: fl.gr / sr2, rl: fr.gl / sl, rr: fr.gr / sr2,
                lDl: fl.dl, lDr: fl.dr, rDl: fr.dl, rDr: fr.dr,
                aLL: fl.al, aLR: fl.ar, aRL: fr.al, aRR: fr.ar, lAz, rAz };
    if (P.hrtf && P.strength > 1) {
      const a = feeds(lAz, 0, false, 0, P.strength - 1), b = feeds(rAz, 0, false, 0, P.strength - 1);
      this.stShelf = [a.al, a.ar, b.al, b.ar];
    } else this.stShelf = [1, 1, 1, 1];

    // Escena: crossover, nivel por distancia (1/d relativo al parlante más cercano, mínimo 1.2 m).
    const prepared = [];
    const near = P.speakers.slice(0, MAX_SOURCES).filter(sp => sp && !sp.muted).map(sp => Math.max(0.5, Math.min(10, sp.dist)));
    const refDist = Math.max(1.2, near.length ? Math.min(...near) : 1.2);
    for (let i = 0; i < MAX_SOURCES; i++) {
      const sp = P.speakers[i];
      const s = this.src[i];
      if (!sp || sp.muted) { s.active = false; prepared.push(null); continue; }
      const [lo, hi] = BAND_RANGES[sp.band] ?? BAND_RANGES.full;
      const d = Math.max(0.5, Math.min(10, sp.dist));
      const wasActive = s.active;
      s.active = true;
      s.ch = sp.channel === 'L' ? 1 : sp.channel === 'R' ? 2 : 0;
      s.lo = lo; s.hi = hi;
      s.hp = lo > 20.5 ? xover(lo, sr, true) : null;
      s.lp = hi < sr * 0.44 ? xover(hi, sr, false) : null;
      s.gain = Math.min(4, Math.pow(10, sp.gainDB / 20))
        * (d >= refDist ? refDist / d : (P.distanceCues ? Math.min(1.6, 1.2 / d) : 1));
      // Aire: más lejos, menos agudos (exagerado hasta 3 m, más suave después).
      const airFc = d <= 3 ? 24000 / d : 8000 * Math.sqrt(3 / d);
      s.air = !P.distanceCues || airFc >= sr * 0.4 ? 1 : 1 - Math.exp(-2 * Math.PI * airFc / sr);
      s.az = Math.max(-Math.PI, Math.min(Math.PI, sp.az * Math.PI / 180 * P.width));
      s.el = sp.el * Math.PI / 180;
      s.dist = d;
      s.aim = P.directivity ? (sp.aim ?? 0) * Math.PI / 180 : 0;
      s.beam = P.directivity ? (BEAMS[sp.band] ?? 1.2) : 0;
      let dir = 1;
      if (s.beam > 0) {
        const to = speakerAxis(s.az, s.el, 0), ax = speakerAxis(s.az, s.el, s.aim);
        dir = directivity(ax[0] * to[0] + ax[1] * to[1] + ax[2] * to[2], s.beam);
      }
      const treble = sp.band === 'tweeter';
      let f;
      if (P.hrtf) {
        // Con HRTF el filtro ya trae nivel, demora y oreja; arriba de 100 % se suma la esfera.
        const extra = feeds(s.az, s.el, false, 0, Math.max(0, P.strength - 1));
        const hc = treble ? 1 + 0.18 * Math.sin(s.el) : 1;
        f = { gl: HRTF_GAIN * hc, gr: HRTF_GAIN * hc, dl: 0, dr: 0,
              al: P.strength > 1 ? extra.al : 1, ar: P.strength > 1 ? extra.ar : 1 };
      } else f = feeds(s.az, s.el, treble, maxITD, P.strength);
      // Campo cercano: a menos de 1 m el oído de ese lado recibe bastante más que el otro.
      const nf = P.distanceCues ? Math.max(0, Math.min(1, (1 - d) / 0.5)) : 0;
      let ngl = 1, ngr = 1;
      if (nf > 0) {
        const x = Math.sin(s.az) * Math.cos(s.el), k = nf * Math.abs(x) * Math.min(1.5, P.strength);
        const nr = 1 + 0.4 * k, fa = Math.max(0.2, 1 - 0.35 * k);
        ngl = x < 0 ? nr : fa; ngr = x > 0 ? nr : fa;
      }
      s.gl = f.gl * ngl; s.gr = f.gr * ngr; s.dl = f.dl; s.dr = f.dr; s.al = f.al * dir; s.ar = f.ar * dir;
      if (!wasActive) s.fresh = true;
      prepared.push(s);
    }
    // Normalización: energía por canal y, como con música todos los parlantes suenan casi igual
    // (sobre todo en graves), también por suma coherente en graves y medios: Σg·0.707 ≤ 1.
    let eL = 0, eR = 0, ampLow = 0, ampMid = 0;
    const full = Math.log2(1000);
    for (const s of prepared) {
      if (!s) continue;
      const e = s.gain * s.gain * Math.log2(s.hi / s.lo) / full;
      if (s.ch !== 2) eL += s.ch === 0 ? e * 0.5 : e;
      if (s.ch !== 1) eR += s.ch === 0 ? e * 0.5 : e;
      if (s.lo < 150 && s.hi > 40) ampLow += s.gain;
      if (s.lo < 2000 && s.hi > 500) ampMid += s.gain;
    }
    const norm = Math.min(1 / Math.sqrt(Math.max(1, eL, eR)), 1.414 / Math.max(1.414, ampLow, ampMid));
    for (const s of prepared) if (s) s.gain *= norm;

    this.prepareRoom(P, prepared);
  }

  /** Fuentes imagen (6 superficies + 2 micro-rebotes si es bombé) y parámetros de la cola FDN. */
  prepareRoom(P, prepared) {
    const sr = this.sr, room = P.room, c = 343;
    const on = P.sceneOn && room.enabled;
    if (on && !this.roomOn) { this.tapLP.fill(0); this.fdn.fill(0); this.fdnZ.fill(0); this.apBuf.fill(0); this.fdnFresh = true; }
    const wasOn = this.roomOn;
    this.roomOn = on;
    for (const t of this.taps) { if (!t.active || !wasOn) t.fresh = true; t.active = false; }
    if (!on) return;
    const g = roomGeometry(room, P.speakers.filter(s => s && !s.muted));
    const W = Math.max(1, g.W), L = Math.max(1, g.L), floorY = g.floorY, ceilY = Math.max(0.4, g.ceilY);
    const mix = Math.pow(10, room.mixDB / 20) * 2.6;
    const lpA = fc => Math.exp(-2 * Math.PI * Math.min(fc, sr * 0.45) / sr);
    const maxDelay = RING - 8;
    // REBOTE: cuánto devuelve cada superficie (0.3× … 1.7×) y qué tan brillante vuelve.
    const refl = Math.max(0, Math.min(1, room.reflectivity ?? 0.5));
    const rg = 0.3 + 1.4 * refl, rf = 0.6 + 0.8 * refl;
    const mirror = [[1, -1, 1], [1, -1, 1], [-1, 1, 1], [-1, 1, 1], [1, 1, -1], [1, 1, -1], [1, -1, 1], [1, -1, 1]];

    prepared.forEach((s, i) => {
      if (!s) return;
      let sx = s.dist * Math.sin(s.az) * Math.cos(s.el), sy = s.dist * Math.sin(s.el), sz = -s.dist * Math.cos(s.az) * Math.cos(s.el);
      sx = Math.max(-W + 0.05, Math.min(W - 0.05, sx));
      sz = Math.max(-L + 0.05, Math.min(L - 0.05, sz));
      sy = Math.max(floorY + 0.05, Math.min(ceilY - 0.05, sy));
      const direct = Math.max(0.3, Math.hypot(sx, sy, sz));
      // Lejos los rebotes llegan casi al nivel del directo: se compensa a medias.
      const farComp = Math.sqrt(Math.min(1, 2.5 / direct));
      const ceilPlane = room.vaulted ? ceilY + 0.6 : ceilY;
      const wallG = 0.62, wallFc = 9000;
      const sideG = room.furnished ? wallG * 0.63 : wallG, sideFc = room.furnished ? 3500 : wallFc;
      const ceilG = room.vaulted ? 0.5 : 0.6, ceilFc = room.vaulted ? 6000 : 8000;
      const axis = speakerAxis(s.az, s.el, s.aim);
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
      images.forEach(([x, y, z, gs, fc0, extra, dAz], k) => {
        const dist = Math.hypot(x, y, z);
        const delay = Math.min(maxDelay, Math.max(1, ((dist - direct) / c + extra) * sr));
        const az = Math.atan2(x, -z) + dAz, el = Math.asin(Math.max(-1, Math.min(1, y / Math.max(0.001, dist))));
        const f = feeds(az, el, false, this.maxITD, P.strength);
        let dirGain = 1, fc = Math.min(sr * 0.45, fc0 * rf);
        if (s.beam > 0) {
          const m = mirror[k], inv = -1 / Math.max(0.001, dist);
          const a = directivity(axis[0] * m[0] * x * inv + axis[1] * m[1] * y * inv + axis[2] * m[2] * z * inv, s.beam);
          dirGain = broadband(a);
          fc = Math.min(fc, 1500 + 18000 * a);
        }
        const gain = mix * Math.min(0.95, gs * rg) * direct / Math.max(direct, dist) * dirGain * farComp;
        const t = this.taps[i * TAPS + k];
        t.active = true; t.a = lpA(fc);
        t.gl = gain * f.gl * broadband(f.al); t.gr = gain * f.gr * broadband(f.ar);
        t.dl = delay + f.dl; t.dr = delay + f.dr;
      });
    });

    const area = (2 * W) * (2 * L);
    let rt60 = 0.42 + 0.09 * (ceilY - floorY - 2.7);
    if (room.vaulted) rt60 += 0.12;
    if (room.carpet) rt60 -= 0.08;
    if (room.furnished) rt60 -= 0.14;
    rt60 += (area / 30 - 1) * 0.1;
    rt60 *= 0.4 + 1.2 * refl;                       // REBOTE: 0.4× … 1.6×
    rt60 = Math.max(0.15, Math.min(2.5, rt60));
    const scale = Math.sqrt(Math.max(0.6, area / 30));
    [29.7, 37.1, 41.1, 43.7].forEach((ms, j) => {
      this.fdnD[j] = Math.min(FDN - 8, Math.max(64, ms * scale * sr / 1000));
      this.fdnG[j] = Math.pow(10, -3 * this.fdnD[j] / (rt60 * sr));
    });
    this.fdnA = lpA((room.furnished ? 3500 : 6000) * (room.carpet ? 0.8 : 1) * (0.6 + 0.8 * refl));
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
    const src = this.src, sb = this.srcBuf, airSt = this.airSt;
    const hrOn = this.hrtfOn && this.hrtf, hrTaps = hrOn ? this.hrtf.taps : 0;
    if (P.spatialOn) this.glide(n, scene);
    const hp = this.hp, hpN = hp.length, hpSt = this.hpSt, hpPre = this.hpPre;
    let peak = this.peakOut * 0.9, limEnv = this.limEnv;
    const limRel = this.limRel;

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
      const t = i / n;
      if (P.spatialOn) {
        // Crossfeed: el oído opuesto recibe una versión filtrada y retrasada.
        this.lpL += cfA * (l - this.lpL); this.lpR += cfA * (r - this.lpR);
        cfL[this.w] = this.lpL; cfR[this.w] = this.lpR;
        if (cross > 0.001) {
          const rd = (this.w - cfDelay) & mask, nrm = 1 / (1 + cross * 0.5);
          const nl = (l + cross * cfR[rd]) * nrm, nr = (r + cross * cfL[rd]) * nrm;
          l = nl; r = nr;
        }
        // Ancho (mid/side)
        const m = (l + r) * 0.5, sd = (l - r) * 0.5 * width;
        l = m + sd; r = m - sd;
        rgL[this.w] = l; rgR[this.w] = r;

        if (scene) {
          const mono = (l + r) * 0.5, inLs = l, inRs = r;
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
            const a0 = s.x0, a1 = s.x1;
            const air = a0[7] + (a1[7] - a0[7]) * t;
            if (air < 0.9999) { airSt[si] += air * (x - airSt[si]); x = airSt[si]; } else airSt[si] = x;
            const gl = a0[0] + (a1[0] - a0[0]) * t, gr = a0[1] + (a1[1] - a0[1]) * t;
            const g = a0[4] + (a1[4] - a0[4]) * t;
            const al = a0[5] + (a1[5] - a0[5]) * t, ar = a0[6] + (a1[6] - a0[6]) * t;
            if (hrOn) {
              this.hrtfRun(si, x, t, hrTaps);
              sL += this.shelf(this.hrL, al, si * 4) * g * gl;
              sR += this.shelf(this.hrR, ar, si * 4 + 2) * g * gr;
            } else {
              const base = si * SRC_DELAY;
              sb[base + sw] = x;
              const dl = a0[2] + (a1[2] - a0[2]) * t, dr = a0[3] + (a1[3] - a0[3]) * t;
              sL += this.shelf(this.readSrc(base, sw, dl), al, si * 4) * g * gl;
              sR += this.shelf(this.readSrc(base, sw, dr), ar, si * 4 + 2) * g * gr;
            }
            this.roomScratch[si] = x * g;
          }
          this.srcW = (sw + 1) & (SRC_DELAY - 1);
          if (roomOn) { this.processRoom(t); sL += this.roomL; sR += this.roomR; }
          l = sL; r = sR;
        } else if (hrOn) {
          // Parlantes estéreo con HRTF medidas (voces 8 y 9).
          const vo = MAX_SOURCES * 4, ss = this.stShelf;
          this.hrtfRun(MAX_SOURCES, rgL[this.w], t, hrTaps); const al = this.hrL, ar = this.hrR;
          this.hrtfRun(MAX_SOURCES + 1, rgR[this.w], t, hrTaps); const bl = this.hrL, br = this.hrR;
          l = (this.shelf(al, ss[0], vo) + this.shelf(bl, ss[2], vo + 4)) * HRTF_STEREO_GAIN;
          r = (this.shelf(ar, ss[1], vo + 2) + this.shelf(br, ss[3], vo + 6)) * HRTF_STEREO_GAIN;
        } else {
          // Dos parlantes virtuales a ±30° con nivel y demora interaural.
          const lNear = readFrac(rgL, vs.lDl), lFar = readFrac(rgL, vs.lDr);
          const rNear = readFrac(rgR, vs.rDl), rFar = readFrac(rgR, vs.rDr);
          const vo = MAX_SOURCES * 4;
          l = this.shelf(lNear, vs.aLL, vo) * vs.ll + this.shelf(rNear, vs.aRL, vo + 4) * vs.rl;
          r = this.shelf(lFar, vs.aLR, vo + 2) * vs.lr + this.shelf(rFar, vs.aRR, vo + 6) * vs.rr;
        }
      }
      this.w = (this.w + 1) & mask;
      if (hpN) {
        l *= hpPre; r *= hpPre;
        for (let f = 0; f < hpN; f++) {
          const c = hp[f], o = f * 4;
          const yl = c.b0 * l + hpSt[o];
          hpSt[o] = c.b1 * l - c.a1 * yl + hpSt[o + 1];
          hpSt[o + 1] = c.b2 * l - c.a2 * yl;
          const yr = c.b0 * r + hpSt[o + 2];
          hpSt[o + 2] = c.b1 * r - c.a1 * yr + hpSt[o + 3];
          hpSt[o + 3] = c.b2 * r - c.a2 * yr;
          l = yl; r = yr;
        }
      }
      // Limitador (ataque instantáneo, 150 ms de salida) antes del recorte suave.
      const pk = Math.max(Math.abs(l), Math.abs(r));
      limEnv = pk > limEnv ? pk : limEnv * limRel + pk * (1 - limRel);
      if (limEnv > 0.89) { const gg = 0.89 / limEnv; l *= gg; r *= gg; }
      l = softClip(l); r = softClip(r);
      outL[i] = l; outR[i] = r;
      const a = Math.max(Math.abs(l), Math.abs(r));
      if (a > peak) peak = a;
    }
    this.limEnv = limEnv;
    this.peakOut = peak;
  }

  /** Avanza cada fuente y cada reflexión ~50 ms hacia su objetivo (una vez por bloque). */
  glide(n, scene) {
    const k = Math.min(1, n / (0.05 * this.sr));
    const hrOn = this.hrtfOn && this.hrtf;
    if (hrOn && !scene) {
      this.hrtfTarget(MAX_SOURCES, this.vs.lAz, 0);
      this.hrtfTarget(MAX_SOURCES + 1, this.vs.rAz, 0);
    }
    if (!scene) return;
    for (const s of this.src) {
      if (!s.active) continue;
      const a0 = s.x0, a1 = s.x1;
      if (s.fresh) {
        a1[0] = s.gl; a1[1] = s.gr; a1[2] = s.dl; a1[3] = s.dr; a1[4] = s.gain; a1[5] = s.al; a1[6] = s.ar; a1[7] = s.air;
        s.fresh = false;
      }
      a0.set(a1);
      a1[0] += (s.gl - a1[0]) * k; a1[1] += (s.gr - a1[1]) * k;
      a1[2] += (s.dl - a1[2]) * k; a1[3] += (s.dr - a1[3]) * k;
      a1[4] += (s.gain - a1[4]) * k;
      a1[5] += (s.al - a1[5]) * k; a1[6] += (s.ar - a1[6]) * k;
      a1[7] += (s.air - a1[7]) * k;
    }
    if (hrOn) this.src.forEach((s, i) => { if (s.active) this.hrtfTarget(i, s.az, s.el); });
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

  /** Deja listo el filtro HRTF de una voz; si cambió, el bloque funde el viejo con el nuevo. */
  hrtfTarget(v, az, el) {
    const h = this.hrtf, n = 2 * h.taps, o = v * HR, st = this.p.strength;
    if (this.hrReady[v] && Math.abs(az - this.hrAz[v]) < 1e-4 && Math.abs(el - this.hrEl[v]) < 1e-4 && st === this.hrS[v]) {
      this.hrFade[v] = 0;
      return;
    }
    const cur = this.hrCur, prev = this.hrPrev;
    if (this.hrReady[v]) prev.set(cur.subarray(o, o + n), o);
    this.hrFade[v] = this.hrReady[v];
    hrtfFill(h, az, el, cur, o);
    const s = Math.min(1, st), fr = this.hrFront;
    if (s < 0.999) for (let q = 0; q < n; q++) cur[o + q] = fr[q] + (cur[o + q] - fr[q]) * s;
    this.hrAz[v] = az; this.hrEl[v] = el; this.hrS[v] = st; this.hrReady[v] = 1;
  }

  /** Convolución de una muestra (deja el resultado en hrL / hrR). */
  hrtfRun(v, x, t, taps) {
    const h = this.hrHist, o = v * HR, wi = this.hrW[v];
    h[o + wi] = x; h[o + wi + 256] = x;
    const win = o + wi + 257 - taps, cur = this.hrCur, c = o, cr = o + taps;
    let l = 0, r = 0;
    for (let k = 0; k < taps; k++) { const hx = h[win + k]; l += hx * cur[c + k]; r += hx * cur[cr + k]; }
    if (this.hrFade[v]) {
      const prev = this.hrPrev;
      let pl = 0, pr = 0;
      for (let k = 0; k < taps; k++) { const hx = h[win + k]; pl += hx * prev[c + k]; pr += hx * prev[cr + k]; }
      l = pl + (l - pl) * t; r = pr + (r - pr) * t;
    }
    this.hrW[v] = (wi + 1) & 255;
    this.hrL = l; this.hrR = r;
  }

  /** Estante de sombra H(s) = (1 + ατs)/(1 + τs), τ = a/(2c), por transformada bilineal. */
  shelf(x, a, o) {
    const st = this.shelfSt;
    const y = (1 + a * this.shTK) * this.shInv * x + (1 - a * this.shTK) * this.shInv * st[o] - this.shA1 * st[o + 1];
    st[o] = x; st[o + 1] = y;
    return y;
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

  /** Allpass de Schroeder (g = 0.6) sobre un tramo de 1024 de apBuf. */
  allpass(x, slot) {
    const base = slot * 1024, i = this.apIdx[slot];
    const delayed = this.apBuf[base + i], v = x + 0.6 * delayed;
    this.apBuf[base + i] = v;
    this.apIdx[slot] = i + 1 >= this.apLen[slot] ? 0 : i + 1;
    return delayed - 0.6 * v;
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
    let tl = (o[0] + o[2]) * this.tailGain, tr = (o[1] + o[3]) * this.tailGain;
    if (this.p.binauralTail) {
      // Graves (< ~500 Hz) casi iguales en los dos oídos y agudos independientes, como en una cabeza.
      const m = (tl + tr) * 0.5, sd = (tl - tr) * 0.5;
      this.tMLP += this.tailLowA * (m - this.tMLP);
      this.tSLP += this.tailLowA * (sd - this.tSLP);
      const mm = this.allpass(this.allpass(m + 0.4142 * this.tMLP, 0), 1);
      const ss = this.allpass(this.allpass(sd - this.tSLP, 2), 3);
      tl = mm + ss; tr = mm - ss;
    }
    this.roomL = outL + tl; this.roomR = outR + tr;
  }
}

const BEAMS = { sub: 0, woofer: 0, mid: 0.6, full: 1.2, tweeter: 1.6 };

function softClip(x) {
  const a = Math.abs(x);
  if (a <= 0.85) return x;
  const y = 0.85 + 0.15 * Math.tanh((a - 0.85) / 0.15);
  return x < 0 ? -y : y;
}
