// Mapa 3D dot-matrix (port de SpatialMap3D.swift). Canvas 2D, sin librerías.
// Mundo: +X derecha, +Y arriba, -Z frente. El oyente está en el origen.
import { roomGeometry } from './dsp.js';

const RED = [215, 25, 33];
const FLOOR_Y = -1.1;
export const CABINET = { sub: 0.34, woofer: 0.26, full: 0.24, mid: 0.2, tweeter: 0.15 };
export const SHORT = { full: 'FULL', sub: 'SUB', woofer: 'LOW', mid: 'MID', tweeter: 'TOP' };

const v = (x, y, z) => ({ x, y, z });
const add = (a, b) => v(a.x + b.x, a.y + b.y, a.z + b.z);
const sub = (a, b) => v(a.x - b.x, a.y - b.y, a.z - b.z);
const mul = (a, s) => v(a.x * s, a.y * s, a.z * s);
const dot = (a, b) => a.x * b.x + a.y * b.y + a.z * b.z;
const cross = (a, b) => v(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
const len = a => Math.sqrt(dot(a, a));
const norm = a => { const l = len(a); return l > 1e-9 ? mul(a, 1 / l) : a; };
const rgba = (c, a) => `rgba(${c[0]},${c[1]},${c[2]},${a})`;
const WHITE = [255, 255, 255];

export function speakerPosition(sp) {
  const az = sp.az * Math.PI / 180, el = sp.el * Math.PI / 180;
  return v(sp.dist * Math.sin(az) * Math.cos(el), sp.dist * Math.sin(el), -sp.dist * Math.cos(az) * Math.cos(el));
}

class Camera {
  constructor(yaw, pitch, distance, w, h) {
    const target = v(0, -0.35, 0);
    this.position = add(target, v(distance * Math.cos(pitch) * Math.sin(yaw), distance * Math.sin(pitch), distance * Math.cos(pitch) * Math.cos(yaw)));
    this.forward = norm(sub(target, this.position));
    this.right = norm(cross(this.forward, v(0, 1, 0)));
    this.up = cross(this.right, this.forward);
    this.focal = Math.min(w, h) * 1.25;
    this.cx = w / 2; this.cy = h / 2;
  }
  project(p) {
    const rel = sub(p, this.position);
    const z = dot(rel, this.forward);
    if (z <= 0.2) return null;
    return { x: this.cx + dot(rel, this.right) / z * this.focal, y: this.cy - dot(rel, this.up) / z * this.focal, depth: z };
  }
  unproject(sx, sy, planeY) {
    const dx = (sx - this.cx) / this.focal, dy = -(sy - this.cy) / this.focal;
    const dir = norm(add(add(this.forward, mul(this.right, dx)), mul(this.up, dy)));
    if (Math.abs(dir.y) < 1e-4) return null;
    const t = (planeY - this.position.y) / dir.y;
    return t > 0 ? add(this.position, mul(dir, t)) : null;
  }
}

export class Map3D {
  constructor(canvas, { onSelect, onMove }) {
    this.canvas = canvas;
    this.ctx = canvas.getContext('2d');
    this.onSelect = onSelect; this.onMove = onMove;
    this.state = { speakers: [], selected: null, room: null, props: [], enabled: true, level: 0 };
    this.showBounces = true;
    this.cam = { yaw: 0.55, pitch: 0.62, dist: 7.2 };
    this.camTarget = null;
    this.drag = null;
    canvas.addEventListener('pointerdown', e => this.down(e));
    canvas.addEventListener('pointermove', e => this.move(e));
    canvas.addEventListener('pointerup', e => this.up(e));
    canvas.addEventListener('pointercancel', e => this.up(e));
    canvas.addEventListener('wheel', e => { e.preventDefault(); this.zoom(Math.sign(e.deltaY) * 0.5); }, { passive: false });
    const loop = t => { this.draw(t / 1000); requestAnimationFrame(loop); };
    requestAnimationFrame(loop);
  }

  set(s) { Object.assign(this.state, s); }
  view(name) {
    this.camTarget = { '3d': [0.55, 0.62], top: [0, 1.5], front: [Math.PI, 0.18] }[name];
  }
  zoom(d) { this.cam.dist = Math.max(3.5, Math.min(11, this.cam.dist + d)); }

  roomZoom() {
    const { room, speakers } = this.state;
    if (!room) return 1;
    const g = roomGeometry(room, speakers);
    return Math.max(1, (Math.max(g.W, g.L) + 0.4) / 2.2);
  }

  camera() {
    const r = this.canvas.getBoundingClientRect();
    return new Camera(this.cam.yaw, this.cam.pitch, this.cam.dist * this.roomZoom(), r.width, r.height);
  }

  point(e) { const r = this.canvas.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top]; }

  hit(x, y, cam) {
    let best = null;
    for (const sp of this.state.speakers) {
      const pr = cam.project(speakerPosition(sp));
      if (!pr) continue;
      const radius = Math.max(14, CABINET[sp.band] * cam.focal / pr.depth * 0.8);
      if (Math.hypot(pr.x - x, pr.y - y) <= radius && (!best || pr.depth < best.depth)) best = { id: sp.id, depth: pr.depth };
    }
    return best?.id ?? null;
  }

  down(e) {
    this.canvas.setPointerCapture(e.pointerId);
    const [x, y] = this.point(e);
    const id = this.hit(x, y, this.camera());
    this.camTarget = null;
    if (id) { this.drag = { mode: 'speaker', id }; this.onSelect(id); }
    else this.drag = { mode: 'orbit', x, y, yaw: this.cam.yaw, pitch: this.cam.pitch, moved: false };
  }

  move(e) {
    if (!this.drag) return;
    const [x, y] = this.point(e);
    if (this.drag.mode === 'orbit') {
      const dx = x - this.drag.x, dy = y - this.drag.y;
      if (Math.hypot(dx, dy) > 3) this.drag.moved = true;
      this.cam.yaw = this.drag.yaw - dx * 0.008;
      this.cam.pitch = Math.max(0.08, Math.min(1.52, this.drag.pitch + dy * 0.006));
    } else {
      const sp = this.state.speakers.find(s => s.id === this.drag.id);
      if (!sp) return;
      const p = this.camera().unproject(x, y, speakerPosition(sp).y);
      if (!p) return;
      const horizontal = Math.hypot(p.x, p.z);
      const dist = horizontal / Math.max(0.2, Math.cos(sp.el * Math.PI / 180));
      const az = Math.atan2(p.x, -p.z) * 180 / Math.PI;
      this.onMove(sp.id, Math.round(az / 5) * 5, Math.max(0.5, Math.min(10, Math.round(dist * 10) / 10)));
    }
  }

  up() {
    if (this.drag?.mode === 'orbit' && !this.drag.moved) this.onSelect(null);
    this.drag = null;
  }

  draw(time) {
    const c = this.canvas, dpr = window.devicePixelRatio || 1;
    const r = c.getBoundingClientRect();
    if (c.width !== Math.round(r.width * dpr) || c.height !== Math.round(r.height * dpr)) {
      c.width = Math.round(r.width * dpr); c.height = Math.round(r.height * dpr);
    }
    if (this.camTarget) {
      const [ty, tp] = this.camTarget;
      this.cam.yaw += (ty - this.cam.yaw) * 0.18; this.cam.pitch += (tp - this.cam.pitch) * 0.18;
      if (Math.abs(ty - this.cam.yaw) < 1e-3 && Math.abs(tp - this.cam.pitch) < 1e-3) this.camTarget = null;
    }
    const ctx = this.ctx;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, r.width, r.height);
    const cam = this.camera();
    const dots = [];
    const put = (w, size, color, alpha, minR = 0.6) => {
      const pr = cam.project(w);
      if (!pr) return;
      dots.push(pr.x, pr.y, pr.depth, Math.max(minR, size * cam.focal / pr.depth), rgba(color, alpha));
    };
    const { room, enabled, level } = this.state;
    const lvl = enabled ? Math.min(1, Math.max(0, (20 * Math.log10(Math.max(level, 1e-5)) + 48) / 48)) : 0;

    if (room) this.drawRoom(room, cam, put); else this.drawOpenFloor(put);
    this.drawProps(put);
    this.drawSpeakers(put, lvl, time);
    if (room && this.showBounces) this.drawBounces(put, room, time);
    this.drawHead(cam, put);

    // Pintar de atrás hacia adelante.
    const n = dots.length / 5, order = new Array(n);
    for (let i = 0; i < n; i++) order[i] = i;
    order.sort((a, b) => dots[b * 5 + 2] - dots[a * 5 + 2]);
    for (const i of order) {
      const o = i * 5;
      ctx.fillStyle = dots[o + 4];
      ctx.beginPath(); ctx.arc(dots[o], dots[o + 1], dots[o + 3], 0, Math.PI * 2); ctx.fill();
    }
    this.drawLabels(ctx, cam, room);
    if (room && this.showBounces) this.drawBounceLabels(ctx, cam, room);
  }

  drawOpenFloor(put) {
    for (let x = -3.5; x <= 3.5 + 1e-6; x += 0.25)
      for (let z = -3.5; z <= 3.5 + 1e-6; z += 0.25) {
        const r = Math.hypot(x, z);
        if (r <= 3.5) put(v(x, FLOOR_Y, z), 0.011, WHITE, 0.22 * (1 - r / 3.8), 0.5);
      }
    for (const ring of [1, 2, 3]) {
      const n = Math.floor(2 * Math.PI * ring / 0.07);
      for (let i = 0; i < n; i++) { const a = i / n * 2 * Math.PI; put(v(ring * Math.sin(a), FLOOR_Y, -ring * Math.cos(a)), 0.013, WHITE, 0.38, 0.7); }
    }
    for (let f = 0.3; f <= 3.4; f += 0.1) put(v(0, FLOOR_Y, -f), 0.016, RED, 0.55);
  }

  drawRoom(room, cam, put) {
    const g = roomGeometry(room, this.state.speakers);
    const W = g.W, L = g.L, fy = g.floorY, cy = g.ceilY;
    for (let x = -W; x <= W + 1e-6; x += 0.25)
      for (let z = -L; z <= L + 1e-6; z += 0.25) put(v(x, fy, z), 0.011, WHITE, 0.16, 0.5);
    if (room.carpet) {
      const cw = Math.min(W - 0.4, 1.6), cl = Math.min(L - 0.4, 2.0);
      for (let ax = -cw; ax <= cw + 1e-6; ax += 0.125)
        for (let az = -cl; az <= cl + 1e-6; az += 0.125) {
          const border = Math.abs(Math.abs(ax) - cw) < 0.06 || Math.abs(Math.abs(az) - cl) < 0.06;
          put(v(ax, fy + 0.01, az), border ? 0.014 : 0.01, border ? RED : WHITE, border ? 0.7 : 0.3);
        }
    }
    const line = (a, b, step = 0.12, col = WHITE, alpha = 0.4, size = 0.012) => {
      const n = Math.max(1, Math.floor(len(sub(b, a)) / step));
      for (let i = 0; i <= n; i++) put(add(a, mul(sub(b, a), i / n)), size, col, alpha);
    };
    // Corte arquitectónico: no se dibujan las paredes del lado de la cámara.
    const corners = [v(-W, 0, -L), v(W, 0, -L), v(W, 0, L), v(-W, 0, L)];
    const p = cam.position;
    const far = [p.z > -L, p.x < W, p.z < L, p.x > -W];
    for (let i = 0; i < 4; i++) {
      const a = corners[i], b = corners[(i + 1) % 4];
      line(v(a.x, fy, a.z), v(b.x, fy, b.z));
      if (far[i] || far[(i + 3) % 4]) line(v(a.x, fy, a.z), v(a.x, cy, a.z));
      if (!far[i]) continue;
      const n = Math.floor(len(sub(b, a)) / 0.5);
      for (let yy = fy + 0.5; yy < cy - 0.1; yy += 0.5)
        for (let k = 1; k < Math.max(2, n); k++) { const q = add(a, mul(sub(b, a), k / n)); put(v(q.x, yy, q.z), 0.009, WHITE, 0.1, 0.4); }
    }
    if (room.vaulted) {
      const rise = 0.6;
      for (let z = -L; z <= L + 1e-6; z += L / 2) {
        if ((z < -L + 0.01 && !far[0]) || (z > L - 0.01 && !far[2])) continue;
        for (let i = 0; i <= 28; i++) { const t = i / 28; put(v(-W + 2 * W * t, cy + rise * Math.sin(Math.PI * t), z), 0.011, WHITE, 0.32); }
      }
      for (let i = 0; i < 4; i++) if (far[i]) { const a = corners[i], b = corners[(i + 1) % 4]; line(v(a.x, cy, a.z), v(b.x, cy, b.z), 0.2, WHITE, 0.24); }
      line(v(0, cy + rise, -L), v(0, cy + rise, L), 0.15, WHITE, 0.3);
    } else {
      for (let i = 0; i < 4; i++) if (far[i]) { const a = corners[i], b = corners[(i + 1) % 4]; line(v(a.x, cy, a.z), v(b.x, cy, b.z)); }
    }
    if (room.furnished && !this.state.props?.length) {
      const grey = [140, 140, 140];
      const box = (a, b) => {
        for (const yy of [a.y, b.y]) for (const zz of [a.z, b.z]) line(v(a.x, yy, zz), v(b.x, yy, zz), 0.08, grey, 1);
        for (const xx of [a.x, b.x]) for (const zz of [a.z, b.z]) line(v(xx, a.y, zz), v(xx, b.y, zz), 0.08, grey, 1);
        for (const xx of [a.x, b.x]) for (const yy of [a.y, b.y]) line(v(xx, yy, a.z), v(xx, yy, b.z), 0.08, grey, 1);
      };
      box(v(-0.9, fy, 0.45), v(0.9, fy + 0.45, 1.25));
      box(v(-0.9, fy + 0.45, 1.05), v(0.9, fy + 0.85, 1.25));
      box(v(W - 0.35, fy, -1.2), v(W - 0.02, fy + 1.9, 0.4));
      box(v(-W + 0.05, fy, 1.4), v(-W + 0.6, fy + 0.7, 2.2));
    }
    for (let f = 0.3; f <= L - 0.1; f += 0.1) put(v(0, fy, -f), 0.016, RED, 0.55);
  }

  /** Decorado de la escena (consola, monitor, órgano, butacas, escenario…). No suena. */
  drawProps(put) {
    const ink = [158, 158, 158], dim = [102, 102, 102];
    const P = a => v(a[0], a[1], a[2]);
    const line = (a, b, step, col, alpha, size) => {
      const n = Math.max(1, Math.floor(len(sub(b, a)) / step));
      for (let i = 0; i <= n; i++) put(add(a, mul(sub(b, a), i / n)), size, col, alpha, 0.5);
    };
    // Paso de puntos según el tamaño: lo grande (escenario, butacas) no se llena de puntos.
    const stepOf = (a, b) => Math.max(0.05, Math.min(0.2, Math.max(Math.abs(b[0] - a[0]), Math.abs(b[2] - a[2])) / 40));
    for (const [type, a, b] of this.state.props ?? []) {
      if (type === 'box') {
        const st = stepOf(a, b);
        for (const yy of [a[1], b[1]]) for (const zz of [a[2], b[2]]) line(v(a[0], yy, zz), v(b[0], yy, zz), st, ink, 1, 0.011);
        for (const xx of [a[0], b[0]]) for (const zz of [a[2], b[2]]) line(v(xx, a[1], zz), v(xx, b[1], zz), st, ink, 1, 0.011);
        for (const xx of [a[0], b[0]]) for (const yy of [a[1], b[1]]) line(v(xx, yy, a[2]), v(xx, yy, b[2]), st, ink, 1, 0.011);
      } else if (type === 'panel') {
        const st = Math.max(0.06, stepOf(a, b) * 1.4);
        const flatY = Math.abs(b[1] - a[1]) < 1e-6;
        const u = flatY ? v(b[0] - a[0], 0, 0) : (Math.abs(b[0] - a[0]) > Math.abs(b[2] - a[2]) ? v(b[0] - a[0], 0, 0) : v(0, 0, b[2] - a[2]));
        const w = flatY ? v(0, 0, b[2] - a[2]) : v(0, b[1] - a[1], 0);
        const nu = Math.max(2, Math.floor(len(u) / st)), nw = Math.max(2, Math.floor(len(w) / st));
        for (let i = 0; i <= nu; i++) for (let j = 0; j <= nw; j++) {
          const edge = i === 0 || j === 0 || i === nu || j === nw;
          const p = add(add(P(a), mul(u, i / nu)), mul(w, j / nw));
          put(p, edge ? 0.013 : 0.011, edge ? WHITE : [191, 191, 191], edge ? 0.85 : 0.35 + 0.15 * Math.sin(i + j), 0.5);
        }
      } else if (type === 'keys') {
        // Teclas blancas a lo largo del lado mayor, negras en el patrón 2-3.
        const alongZ = Math.abs(b[2] - a[2]) > Math.abs(b[0] - a[0]);
        const L = alongZ ? b[2] - a[2] : b[0] - a[0];
        const n = Math.max(7, Math.floor(Math.abs(L) / 0.023)), black = new Set([0, 1, 3, 4, 5]);
        for (let k = 0; k <= n; k++) {
          const t = k / n;
          const p0 = alongZ ? v(a[0], b[1], a[2] + L * t) : v(a[0] + L * t, b[1], a[2]);
          const p1 = alongZ ? v(b[0], b[1], a[2] + L * t) : v(a[0] + L * t, b[1], b[2]);
          line(p0, p1, 0.03, WHITE, 0.8, 0.008);
          if (k < n && black.has(k % 7)) {
            const q = alongZ ? v(0, 0.012, L / n * 0.5) : v(L / n * 0.5, 0.012, 0);
            put(add(add(p0, mul(sub(p1, p0), 0.6)), q), 0.012, [38, 38, 38], 1, 0.6);
          }
        }
      } else if (type === 'faders') {
        // Grilla de perillas y una fila de faders rojos.
        const flatY = Math.abs(b[1] - a[1]) < 0.1;
        const cols = Math.max(3, Math.floor(Math.max(Math.abs(b[0] - a[0]), flatY ? 0 : Math.abs(b[2] - a[2])) / 0.06)), rows = 4;
        for (let c = 0; c <= cols; c++) for (let r = 0; r <= rows; r++) {
          const t = c / cols, s = r / rows, fader = r === rows;
          const p = flatY ? v(a[0] + (b[0] - a[0]) * t, b[1] + 0.004, a[2] + (b[2] - a[2]) * s)
                          : v(a[0], a[1] + (b[1] - a[1]) * s, a[2] + (b[2] - a[2]) * t);
          put(p, fader ? 0.012 : 0.009, fader ? RED : dim, fader ? 0.85 : 1, 0.5);
        }
      } else if (type === 'line') {
        line(P(a), P(b), 0.06, ink, 1, 0.012);
      }
    }
  }

  drawSpeakers(put, lvl, time) {
    const { speakers, selected, enabled } = this.state;
    for (const sp of speakers) {
      const isSel = sp.id === selected;
      const base = !enabled || sp.muted ? [82, 82, 82] : isSel ? RED : WHITE;
      const c = speakerPosition(sp);
      const size = CABINET[sp.band], half = size / 2;
      const n = sp.band === 'sub' ? 5 : 4;
      const az = (sp.az + (this.state.aimOn ? sp.aim ?? 0 : 0)) * Math.PI / 180;
      const fwd = v(-Math.sin(az), 0, Math.cos(az)), right = v(Math.cos(az), 0, Math.sin(az)), up = v(0, 1, 0);
      for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) for (let k = 0; k < n; k++) {
        if (!(i === 0 || j === 0 || k === 0 || i === n - 1 || j === n - 1 || k === n - 1)) continue;
        const u = (i / (n - 1) - 0.5) * size;
        const vv = (j / (n - 1) - 0.5) * size * (sp.band === 'tweeter' ? 0.8 : 1.3);
        const w = (k / (n - 1) - 0.5) * size;
        put(add(add(add(c, mul(right, u)), mul(up, vv)), mul(fwd, w)), 0.016, base, k === n - 1 ? 1 : 0.55);
      }
      for (let i = 0; i < 14; i++) {
        const a = i / 14 * 2 * Math.PI;
        const p = add(add(add(c, mul(fwd, half + 0.01)), mul(right, Math.cos(a) * half * 0.55)), mul(up, Math.sin(a) * half * 0.55));
        put(p, 0.013, isSel ? WHITE : RED, sp.muted || !enabled ? 0.3 : 0.9);
      }
      for (let y = FLOOR_Y; y < c.y - half * 1.3; y += 0.08) put(v(c.x, y, c.z), 0.008, base, 0.3);
      for (let i = 0; i < 16; i++) { const a = i / 16 * 2 * Math.PI; put(v(c.x + Math.cos(a) * half, FLOOR_Y, c.z + Math.sin(a) * half), 0.01, base, 0.4); }
      const toHead = mul(c, -1), L = len(toHead), rays = Math.floor(L / 0.09);
      for (let i = 1; i < Math.max(2, rays); i++) {
        const t = i / rays;
        const phase = (t - time * 0.9) % 0.25;
        const pulse = lvl > 0 && !sp.muted && Math.abs(phase) < 0.03 ? lvl : 0;
        put(add(c, mul(toHead, t)), 0.009 + pulse * 0.012, base, 0.12 + pulse * 0.7);
      }
    }
  }

  /** Caminos de rebote en piso y techo (fuentes imagen), con frentes de onda en cámara lenta. */
  bounces(room) {
    const g = roomGeometry(room, this.state.speakers);
    const ceil = room.vaulted ? g.ceilY + 0.6 : g.ceilY;     // mismo plano que usa el DSP
    const mix = Math.pow(10, room.mixDB / 20) * 2.6;           // misma calibración que el DSP
    const refl = Math.max(0, Math.min(1, room.reflectivity ?? 0.5)), rg = 0.3 + 1.4 * refl, rf = 0.6 + 0.8 * refl;
    const surf = {
      PISO: room.carpet ? [Math.min(0.95, 0.42 * rg), 1400 * rf, 'ALFOMBRA'] : [Math.min(0.95, 0.7 * rg), 11000 * rf, 'PISO DURO'],
      TECHO: room.vaulted ? [Math.min(0.95, 0.5 * rg), 6000 * rf, 'TECHO BOMBÉ'] : [Math.min(0.95, 0.6 * rg), 8000 * rf, 'TECHO PLANO'],
    };
    const out = [];
    for (const sp of this.state.speakers) {
      if (sp.muted) continue;
      const s = speakerPosition(sp);
      for (const [kind, plane] of [['PISO', g.floorY], ['TECHO', ceil]]) {
        const img = v(s.x, 2 * plane - s.y, s.z);            // fuente espejada
        const t = plane / img.y;                             // la recta oyente→imagen corta el plano
        if (!(t > 0 && t < 1)) continue;
        const p = mul(img, t);
        const d1 = len(sub(p, s)), d2 = len(p), direct = Math.max(0.3, len(s));
        const [gs, fc, material] = surf[kind];
        // Nivel del rebote respecto del sonido directo: mezcla × absorción × distancia extra.
        const gainDB = 20 * Math.log10(mix * gs * direct / Math.max(direct, d1 + d2));
        out.push({ sp, kind, s, p, d1, d2, delayMs: (d1 + d2 - direct) / 343 * 1000, gainDB, fc, material });
      }
    }
    return out;
  }

  drawBounces(put, room, time) {
    const sel = this.state.selected;
    const speed = 2.4, spacing = 4.8;       // m/s en cámara lenta; un frente cada 2 s
    for (const b of this.bounces(room)) {
      const focus = b.sp.id === sel;
      const col = b.kind === 'PISO' ? RED : WHITE;
      const base = focus ? 0.75 : sel ? 0.05 : 0.16;
      const seg = (a, c, len0) => {
        const L = len(sub(c, a)), n = Math.max(1, Math.floor(L / 0.07));
        for (let i = 0; i <= n; i++) put(add(a, mul(sub(c, a), i / n)), focus ? 0.012 : 0.008, col, base, focus ? 0.9 : 0.6);
        return L + len0;
      };
      seg(b.s, b.p, 0); seg(b.p, v(0, 0, 0), 0);
      if (!focus) continue;
      // Frentes de onda: viajan desde el parlante, rebotan y llegan al oyente.
      const total = b.d1 + b.d2, phase = (time * speed) % spacing;
      for (let s0 = phase; s0 <= total; s0 += spacing) {
        for (let k = 0; k < 4; k++) {
          const s = s0 - k * 0.06;
          if (s < 0) continue;
          const pt = s <= b.d1 ? add(b.s, mul(sub(b.p, b.s), s / b.d1)) : mul(b.p, 1 - (s - b.d1) / b.d2);
          put(pt, 0.036 - k * 0.007, col, 1 - k * 0.22, 1.6);
        }
      }
      // Onda en la superficie cuando el frente toca el piso o el techo.
      const age = (((phase - b.d1) % spacing) + spacing) % spacing / speed;
      if (age < 0.9) {
        const r = 0.05 + age * 0.45, n = 22;
        for (let i = 0; i < n; i++) {
          const a = i / n * 2 * Math.PI;
          put(add(b.p, v(Math.cos(a) * r, 0, Math.sin(a) * r)), 0.014, col, 0.9 * (1 - age / 0.9), 0.9);
        }
      }
      put(b.p, 0.02, col, 0.9);
    }
  }

  drawBounceLabels(ctx, cam, room) {
    const sel = this.state.selected;
    if (!sel) return;
    ctx.font = 'bold 9px ui-monospace, Menlo, monospace';
    for (const b of this.bounces(room)) {
      if (b.sp.id !== sel) continue;
      const pr = cam.project(b.p);
      if (!pr) continue;
      const y = pr.y + (b.kind === 'PISO' ? 16 : -22);
      ctx.font = 'bold 9px ui-monospace, Menlo, monospace';
      ctx.fillStyle = b.kind === 'PISO' ? 'rgb(215,25,33)' : '#fff';
      ctx.fillText(`${b.kind}  +${b.delayMs.toFixed(1)} MS  ${b.gainDB.toFixed(1).replace('-', '−')} DB`, pr.x, y);
      ctx.font = '8px ui-monospace, Menlo, monospace';
      ctx.fillStyle = '#8c8c8c';
      const k = b.fc >= 10000 ? `${(b.fc / 1000).toFixed(0)}` : `${(b.fc / 1000).toFixed(1)}`;
      ctx.fillText(`${b.material} · AGUDOS HASTA ${k} KHZ`, pr.x, y + 11);
    }
  }

  drawHead(cam, put) {
    const headR = 0.17, toCam = norm(cam.position), count = 220;
    for (let i = 0; i < count; i++) {
      const yv = 1 - 2 * (i + 0.5) / count, rad = Math.sqrt(1 - yv * yv), th = i * 2.399963;
      const nrm = v(Math.cos(th) * rad, yv, Math.sin(th) * rad);
      put(mul(nrm, headR), 0.012, WHITE, 0.25 + 0.75 * Math.max(0, dot(nrm, toCam)));
    }
    for (let t = headR; t < 0.55; t += 0.04) put(v(0, 0, -t), 0.016, RED, 1);
    for (const s of [-1, 1]) put(v(s * (headR + 0.03), 0, 0), 0.03, [179, 179, 179], 1);
  }

  drawLabels(ctx, cam, room) {
    ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
    const R = room ? roomGeometry(room, this.state.speakers) : { W: 3.75, L: 3.75 };
    const marks = [['FRENTE', v(0, FLOOR_Y, -R.L - 0.2)], ['ATRÁS', v(0, FLOOR_Y, R.L + 0.2)],
      ['IZQ', v(-R.W - 0.2, FLOOR_Y, 0)], ['DER', v(R.W + 0.2, FLOOR_Y, 0)]];
    if (!room) marks.push(['1M', v(0.7, FLOOR_Y, -0.75)], ['2M', v(1.42, FLOOR_Y, -1.45)], ['3M', v(2.13, FLOOR_Y, -2.15)]);
    ctx.font = '8px ui-monospace, Menlo, monospace'; ctx.fillStyle = '#737373';
    for (const [t, w] of marks) { const pr = cam.project(w); if (pr) ctx.fillText(t, pr.x, pr.y); }
    for (const sp of this.state.speakers) {
      const pr = cam.project(add(speakerPosition(sp), v(0, CABINET[sp.band] * 0.9 + 0.08, 0)));
      if (!pr) continue;
      const isSel = sp.id === this.state.selected;
      ctx.font = 'bold 9px ui-monospace, Menlo, monospace';
      ctx.fillStyle = isSel ? 'rgb(215,25,33)' : sp.muted ? '#666' : '#fff';
      ctx.fillText(sp.name.toUpperCase(), pr.x, pr.y - 6);
      ctx.font = '7px ui-monospace, Menlo, monospace'; ctx.fillStyle = '#808080';
      ctx.fillText(`${sp.channel === 'LR' ? 'L+R' : sp.channel} · ${SHORT[sp.band]}`, pr.x, pr.y + 5);
    }
  }
}
