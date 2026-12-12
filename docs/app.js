// VOID EQ — versión web. Captura el audio de otra pestaña y lo procesa con el mismo DSP que la app de Mac.
import { BANDS, MAX_SOURCES, eqResponseDB, preampDB } from './dsp.js';
import { Map3D, SHORT } from './map3d.js';

const $ = id => document.getElementById(id);
const uid = () => Math.random().toString(36).slice(2, 10);

// ---------- Datos ----------

const EQ_PRESETS = {
  PLANO: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0], GRAVES: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0],
  AGUDOS: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6], VOCES: [-2, -2, -1, 0, 2, 4, 4, 3, 1, 0],
  ROCK: [4, 3, 2, 0, -1, -1, 1, 3, 4, 4], ELECTRO: [5, 4, 2, 0, -1, 1, 0, 2, 4, 5],
  ACUSTICO: [3, 2, 1, 1, 2, 2, 3, 3, 2, 1], NOCHE: [-2, -1, 0, 1, 2, 2, 1, 0, -2, -4],
};
const BAND_LABEL = ['31', '62', '125', '250', '500', '1K', '2K', '4K', '8K', '16K'];
const BAND_NAMES = { full: 'Completo', sub: 'Subwoofer', woofer: 'Woofer', mid: 'Medios', tweeter: 'Agudos' };

const S = (name, band, channel, az, el = 0, dist = 1.2, gainDB = 0) => ({ name, band, channel, az, el, dist, gainDB, muted: false });
const SCENES = [
  { name: 'ESTÉREO 2.1', detail: 'Dos monitores + sub', speakers: [S('L', 'full', 'L', -30), S('R', 'full', 'R', 30), S('SUB', 'sub', 'LR', 0, -20, 1.5)] },
  { name: 'ESTUDIO', detail: 'Campo cercano, seco', speakers: [S('L', 'full', 'L', -30, 0, 0.8), S('R', 'full', 'R', 30, 0, 0.8), S('SUB', 'sub', 'LR', 0, -15, 1.0, -3)] },
  { name: 'CINE 5.1', detail: 'Frente, centro y surround', speakers: [S('FL', 'full', 'L', -30), S('C', 'full', 'LR', 0, 0, 1.2, -3), S('FR', 'full', 'R', 30),
    S('SL', 'full', 'L', -110, 10, 1.2, -3), S('SR', 'full', 'R', 110, 10, 1.2, -3), S('LFE', 'sub', 'LR', 0, -20, 1.6)] },
  { name: 'ENVOLVENTE 7.1', detail: 'Rodeado de parlantes', speakers: [S('FL', 'full', 'L', -30), S('C', 'full', 'LR', 0, 0, 1.2, -3), S('FR', 'full', 'R', 30),
    S('SL', 'full', 'L', -90, 8, 1.2, -4), S('SR', 'full', 'R', 90, 8, 1.2, -4), S('BL', 'full', 'L', -150, 12, 1.2, -6),
    S('BR', 'full', 'R', 150, 12, 1.2, -6), S('LFE', 'sub', 'LR', 0, -20, 1.6)] },
  { name: 'CLUB', detail: 'Torres de 3 vías + subs', speakers: [S('TOP L', 'tweeter', 'L', -40, 28, 2.6), S('TOP R', 'tweeter', 'R', 40, 28, 2.6),
    S('MID L', 'mid', 'L', -40, 10, 2.6), S('MID R', 'mid', 'R', 40, 10, 2.6), S('LOW L', 'woofer', 'L', -40, -8, 2.6),
    S('LOW R', 'woofer', 'R', 40, -8, 2.6), S('SUB L', 'sub', 'LR', -18, -25, 2.0), S('SUB R', 'sub', 'LR', 18, -25, 2.0)] },
  { name: 'ESCENARIO', detail: 'En vivo, con ambiente', speakers: [S('PA L', 'full', 'L', -45, 12, 3), S('VOZ', 'mid', 'LR', 0, 4, 2.6),
    S('PA R', 'full', 'R', 45, 12, 3), S('SUB', 'sub', 'LR', 0, -22, 2.8), S('SALA L', 'full', 'L', -135, 30, 3, -9), S('SALA R', 'full', 'R', 135, 30, 3, -9)] },
];
const CUSTOM = 'PERSONALIZADA';
const withIds = list => list.map(s => ({ ...s, id: uid() }));

const DEFAULTS = {
  power: true, eqOn: true, gains: [...EQ_PRESETS.PLANO], preset: 'PLANO',
  spatialOn: true, width: 1, crossfeed: 0.3, strength: 1, sceneOn: true,
  scene: 'CINE 5.1', speakers: withIds(SCENES[2].speakers),
  room: { enabled: true, height: 2.7, vaulted: false, carpet: true, furnished: true, mixDB: -14 },
};
const KEY = 'voideq.web.v1';
let st;
try { st = { ...structuredClone(DEFAULTS), ...JSON.parse(localStorage.getItem(KEY) || '{}') }; } catch { st = structuredClone(DEFAULTS); }
st.room = { ...DEFAULTS.room, ...st.room };
let selected = null;

// ---------- Audio ----------

let ctx = null, node = null, srcNode = null, stream = null, mediaEl = null, level = 0;

function dspParams() {
  return {
    bypass: !st.power, eqOn: st.eqOn, gains: st.gains, spatialOn: st.spatialOn, width: st.width,
    crossfeed: st.crossfeed, strength: st.strength ?? 1, sceneOn: st.sceneOn, speakers: st.speakers.slice(0, MAX_SOURCES), room: st.room,
  };
}

async function ensureContext() {
  if (ctx) { if (ctx.state === 'suspended') await ctx.resume(); return; }
  ctx = new AudioContext({ latencyHint: 'interactive' });
  await ctx.audioWorklet.addModule('worklet.js');
  node = new AudioWorkletNode(ctx, 'void-eq', {
    numberOfInputs: 1, numberOfOutputs: 1, outputChannelCount: [2],
    channelCount: 2, channelCountMode: 'explicit', channelInterpretation: 'speakers',
  });
  node.port.onmessage = e => { level = e.data.level; };
  node.connect(ctx.destination);
  node.port.postMessage(dspParams());
  $('sr').textContent = `${(ctx.sampleRate / 1000).toFixed(1)} KHZ · AUDIOWORKLET · 32 BIT FLOAT`;
}

function disconnectSource() {
  srcNode?.disconnect(); srcNode = null;
  stream?.getTracks().forEach(t => t.stop()); stream = null;
  if (mediaEl) { mediaEl.pause(); mediaEl.src = ''; mediaEl = null; }
}

function setStatus(text, live) {
  $('status').textContent = text;
  $('dot').classList.toggle('on', live);
  $('btnCapture').classList.toggle('live', live && !!stream);
  $('btnCapture').textContent = stream ? 'DETENER' : 'CAPTURAR PESTAÑA';
}

function hint(html, err = false) { const h = $('hint'); h.innerHTML = html; h.classList.toggle('err', err); }

async function captureTab() {
  if (stream) { disconnectSource(); setStatus('SIN AUDIO', false); return; }
  if (!navigator.mediaDevices?.getDisplayMedia) {
    hint('Este navegador no puede capturar el audio de otras pestañas. Usá Chrome o Edge de escritorio, o probá con <b>ARCHIVO</b>.', true);
    return;
  }
  try {
    await ensureContext();
    const s = await navigator.mediaDevices.getDisplayMedia({
      video: true,
      audio: { suppressLocalAudioPlayback: true, echoCancellation: false, noiseSuppression: false, autoGainControl: false },
      preferCurrentTab: false, selfBrowserSurface: 'exclude', surfaceSwitching: 'include', systemAudio: 'include',
    });
    const audio = s.getAudioTracks()[0];
    s.getVideoTracks().forEach(t => t.stop());       // solo queremos el audio
    if (!audio) {
      hint('No llegó audio: al compartir, elegí una <b>pestaña</b> y dejá marcado <b>“Compartir audio de la pestaña”</b>.', true);
      return;
    }
    disconnectSource();
    stream = new MediaStream([audio]);
    srcNode = ctx.createMediaStreamSource(stream);
    srcNode.connect(node);
    audio.addEventListener('ended', () => { disconnectSource(); setStatus('CAPTURA TERMINADA', false); });
    setStatus(`PESTAÑA · ${audio.label || 'AUDIO'}`.slice(0, 48).toUpperCase(), true);
    hint('Capturando. La pestaña original queda en silencio y la escuchás procesada acá. Para cortar tocá <b>DETENER</b> o “Dejar de compartir”.');
  } catch (e) {
    if (e.name !== 'NotAllowedError') hint(`No se pudo capturar: ${e.message}`, true);
  }
}

async function playFile(file) {
  await ensureContext();
  disconnectSource();
  mediaEl = new Audio(URL.createObjectURL(file));
  mediaEl.loop = true;
  srcNode = ctx.createMediaElementSource(mediaEl);
  srcNode.connect(node);
  await mediaEl.play();
  setStatus(`ARCHIVO · ${file.name}`.slice(0, 48).toUpperCase(), true);
}

// ---------- Estado → DSP + UI ----------

let saveTimer = 0;
function commit({ rebuild = true } = {}) {
  node?.port.postMessage(dspParams());
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => localStorage.setItem(KEY, JSON.stringify(st)), 250);
  if (rebuild) render();
  else renderLight();
}

function markCustom() { st.scene = CUSTOM; }

// ---------- UI ----------

const DOT = {
  V: '#...#|#...#|#...#|#...#|#...#|.#.#.|..#..', O: '.###.|#...#|#...#|#...#|#...#|#...#|.###.',
  I: '.###.|..#..|..#..|..#..|..#..|..#..|.###.', D: '####.|#...#|#...#|#...#|#...#|#...#|####.',
  E: '#####|#....|#....|####.|#....|#....|#####', Q: '.###.|#...#|#...#|#...#|#.#.#|#..#.|.##.#', ' ': '.....|.....|.....|.....|.....|.....|.....',
};
function drawLogo() {
  const c = $('logo'), g = c.getContext('2d'), dot = 7, gap = 1.6, step = dot + gap;
  g.clearRect(0, 0, c.width, c.height);
  [...'VOID EQ'].forEach((ch, i) => {
    DOT[ch].split('|').forEach((row, y) => [...row].forEach((px, x) => {
      g.fillStyle = px === '#' ? '#fff' : '#161616';
      g.beginPath(); g.arc(i * 6 * step + x * step + dot / 2, y * step + dot / 2 + 2, dot / 2, 0, Math.PI * 2); g.fill();
    }));
  });
}

function drawCurve() {
  const c = $('curve'), dpr = devicePixelRatio || 1, w = c.clientWidth, h = 120;
  c.width = w * dpr; c.height = h * dpr;
  const g = c.getContext('2d'); g.setTransform(dpr, 0, 0, dpr, 0, 0);
  g.fillStyle = '#2a2a2a';
  for (let x = 0; x < w; x += 16) for (let y = 8; y < h - 16; y += 16) g.fillRect(x, y, 1, 1);
  const sr = ctx?.sampleRate ?? 48000, pts = 96;
  for (let i = 0; i <= pts; i++) {
    const f = 20 * Math.pow(1000, i / pts);
    const db = st.eqOn ? eqResponseDB(st.gains, f, sr) : 0;
    const y = (h - 24) / 2 - db * 3.2;
    g.fillStyle = '#fff';
    g.beginPath(); g.arc(4 + i / pts * (w - 8), Math.max(3, Math.min(h - 22, y)), 1.8, 0, Math.PI * 2); g.fill();
  }
  g.fillStyle = '#666'; g.font = '9px ui-monospace, Menlo, monospace';
  [['20', 0], ['100', 0.233], ['1K', 0.567], ['10K', 0.9], ['20K', 1]].forEach(([t, p]) => {
    g.textAlign = p === 0 ? 'left' : p === 1 ? 'right' : 'center';
    g.fillText(t, 4 + p * (w - 8), h - 4);
  });
}

function buildEQ() {
  const box = $('bands');
  box.innerHTML = '';
  BANDS.forEach((_, b) => {
    const d = document.createElement('div');
    d.className = 'band';
    d.innerHTML = `<span class="val"></span><input type="range" min="-12" max="12" step="1" aria-label="${BAND_LABEL[b]} Hz"><span class="hz">${BAND_LABEL[b]}</span>`;
    const input = d.querySelector('input');
    input.addEventListener('input', () => { st.gains[b] = +input.value; st.preset = ''; commit({ rebuild: false }); });
    box.appendChild(d);
  });
  const pr = $('presets');
  pr.innerHTML = '';
  for (const name of Object.keys(EQ_PRESETS)) {
    const btn = document.createElement('button');
    btn.className = 'pill'; btn.textContent = name; btn.dataset.preset = name;
    btn.onclick = () => { st.gains = [...EQ_PRESETS[name]]; st.preset = name; commit({ rebuild: false }); };
    pr.appendChild(btn);
  }
}

function renderLight() {
  [...$('bands').children].forEach((d, b) => {
    const g = st.gains[b];
    d.querySelector('input').value = g;
    d.querySelector('.val').textContent = g > 0 ? `+${g}` : `${g}`;
  });
  document.querySelectorAll('[data-preset]').forEach(b => b.classList.toggle('on', b.dataset.preset === st.preset));
  $('preamp').textContent = `PRE ${(st.eqOn ? preampDB(st.gains, ctx?.sampleRate ?? 48000) : 0).toFixed(1)} DB`;
  $('eqOn').checked = st.eqOn; $('spatialOn').checked = st.spatialOn; $('sceneOn').checked = st.sceneOn; $('power').checked = st.power;
  $('strength').value = Math.round((st.strength ?? 1) * 100); $('strengthV').textContent = `${Math.round((st.strength ?? 1) * 100)}%`;
  $('width').value = Math.round(st.width * 100); $('widthV').textContent = `${Math.round(st.width * 100)}%`;
  $('crossfeed').value = Math.round(st.crossfeed * 100); $('crossV').textContent = `${Math.round(st.crossfeed * 100)}%`;
  $('sceneName').textContent = st.scene;
  $('roomOn').checked = st.room.enabled;
  $('height').value = Math.round(st.room.height * 10); $('heightV').textContent = `${st.room.height.toFixed(1)} M`;
  $('mix').value = st.room.mixDB; $('mixV').textContent = `${st.room.mixDB} DB`;
  document.querySelectorAll('[data-room]').forEach(g => g.querySelectorAll('button').forEach(b =>
    b.classList.toggle('on', +b.dataset.v === +st.room[g.dataset.room])));
  $('roomCtl').classList.toggle('disabled', !st.room.enabled);
  drawCurve();
  map.set({ speakers: st.speakers, selected, room: st.room.enabled ? st.room : null, enabled: st.power && st.spatialOn && st.sceneOn });
}

function scenePreview(canvas, speakers, on) {
  const dpr = devicePixelRatio || 1, w = canvas.clientWidth || 120, h = 38;
  canvas.width = w * dpr; canvas.height = h * dpr;
  const g = canvas.getContext('2d'); g.setTransform(dpr, 0, 0, dpr, 0, 0);
  const cx = w / 2, cy = h * 0.62, sc = h * 0.2, ink = on ? '0,0,0' : '255,255,255';
  for (let i = 0; i < 24; i++) {
    const a = i / 24 * 2 * Math.PI;
    g.fillStyle = `rgba(${ink},.25)`; g.beginPath(); g.arc(cx + Math.sin(a) * sc * 1.5, cy - Math.cos(a) * sc * 1.5, 0.7, 0, 7); g.fill();
  }
  g.fillStyle = '#D71921'; g.beginPath(); g.arc(cx, cy, 2.5, 0, 7); g.fill();
  for (const sp of speakers) {
    const a = sp.az * Math.PI / 180, r = (0.25 + 0.75 * Math.log(Math.max(0.5, Math.min(10, sp.dist)) / 0.5) / Math.log(20)) * sc * 2.2, d = sp.band === 'sub' ? 2.5 : 1.75;
    g.fillStyle = `rgb(${ink})`; g.beginPath(); g.arc(cx + Math.sin(a) * r, cy - Math.cos(a) * r * 0.75, d, 0, 7); g.fill();
  }
}

function render() {
  // Escenas
  const tiles = $('tiles');
  tiles.innerHTML = '';
  for (const sc of SCENES) {
    const on = st.scene === sc.name;
    const t = document.createElement('button');
    t.className = 'tile' + (on ? ' on' : '');
    t.innerHTML = `<canvas></canvas><b>${sc.name}</b><small>${sc.detail.toUpperCase()}</small>`;
    t.onclick = () => { st.speakers = withIds(sc.speakers); st.scene = sc.name; st.sceneOn = true; selected = null; commit(); };
    tiles.appendChild(t);
    requestAnimationFrame(() => scenePreview(t.querySelector('canvas'), sc.speakers, on));
  }
  // Parlantes
  $('spCount').textContent = `PARLANTES ${st.speakers.length}/${MAX_SOURCES}`;
  $('addSp').disabled = st.speakers.length >= MAX_SOURCES;
  const list = $('spList');
  list.innerHTML = '';
  for (const sp of st.speakers) {
    const row = document.createElement('div');
    row.className = 'sp' + (sp.id === selected ? ' on' : '') + (sp.muted ? ' muted' : '');
    row.innerHTML = `<i></i><span>${esc(sp.name.toUpperCase())}</span><span>${sp.channel === 'LR' ? 'L+R' : sp.channel} · ${SHORT[sp.band]} · ${sp.az}°</span>`;
    row.onclick = () => { selected = sp.id; render(); };
    list.appendChild(row);
  }
  renderInspector();
  renderLight();
}

const esc = s => s.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

function updateSpeaker(id, fn, { rebuild = false } = {}) {
  const sp = st.speakers.find(s => s.id === id);
  if (!sp) return;
  fn(sp);
  sp.az = Math.max(-180, Math.min(180, sp.az)); sp.el = Math.max(-60, Math.min(60, sp.el));
  sp.dist = Math.max(0.5, Math.min(10, sp.dist)); sp.gainDB = Math.max(-24, Math.min(12, sp.gainDB));
  if (st.scene !== CUSTOM) rebuild = true;   // redibuja las miniaturas de escenas una vez
  markCustom();
  commit({ rebuild });
  if (!rebuild) { refreshInspectorValues(sp); refreshListRow(sp); }
}

function slider(label, key, min, max, step, fmt) {
  return `<div class="slider"><div class="sl-head"><span>${label}</span><b data-out="${key}"></b></div>
    <input type="range" data-key="${key}" min="${min}" max="${max}" step="${step}"></div>`;
}
const FMT = { az: v => `${v}°`, el: v => `${v}°`, dist: v => `${v.toFixed(1)} M`, gainDB: v => `${v > 0 ? '+' : ''}${v} DB` };

function renderInspector() {
  const box = $('inspector');
  const sp = st.speakers.find(s => s.id === selected);
  box.hidden = !sp;
  if (!sp) return;
  box.innerHTML = `
    <div class="card-head small" style="margin-top:0"><span class="idx">03</span><h3>SELECCIÓN</h3></div>
    <input class="name-in" maxlength="24" value="${esc(sp.name)}">
    <div class="label" style="margin-top:12px">CANAL</div>
    <div class="pills">${['L', 'LR', 'R'].map(c => `<button class="pill${sp.channel === c ? ' on' : ''}" data-ch="${c}">${c === 'LR' ? 'L+R' : c}</button>`).join('')}</div>
    <div class="label">BANDA</div>
    <div class="pills">${Object.keys(SHORT).map(b => `<button class="pill${sp.band === b ? ' on' : ''}" data-band="${b}" title="${BAND_NAMES[b]}">${SHORT[b]}</button>`).join('')}</div>
    ${slider('AZIMUT', 'az', -180, 180, 5)}${slider('ALTURA', 'el', -60, 60, 5)}
    ${slider('DISTANCIA', 'dist', 0.5, 10, 0.1)}${slider('GANANCIA', 'gainDB', -24, 12, 1)}
    <div class="inline"><span class="label">SILENCIAR</span><label class="toggle"><input type="checkbox" data-mute><span></span></label></div>
    <button class="pill" data-del>ELIMINAR PARLANTE</button>`;
  box.querySelector('.name-in').oninput = e => updateSpeaker(sp.id, s => { s.name = e.target.value.slice(0, 24) || '—'; });
  box.querySelectorAll('[data-ch]').forEach(b => b.onclick = () => updateSpeaker(sp.id, s => { s.channel = b.dataset.ch; }, { rebuild: true }));
  box.querySelectorAll('[data-band]').forEach(b => b.onclick = () => updateSpeaker(sp.id, s => { s.band = b.dataset.band; }, { rebuild: true }));
  box.querySelectorAll('[data-key]').forEach(inp => inp.oninput = () => updateSpeaker(sp.id, s => { s[inp.dataset.key] = +inp.value; }));
  box.querySelector('[data-mute]').onchange = e => updateSpeaker(sp.id, s => { s.muted = e.target.checked; }, { rebuild: true });
  box.querySelector('[data-del]').onclick = () => { st.speakers = st.speakers.filter(s => s.id !== sp.id); selected = null; markCustom(); commit(); };
  refreshInspectorValues(sp);
}

function refreshInspectorValues(sp) {
  const box = $('inspector');
  if (box.hidden) return;
  box.querySelectorAll('[data-key]').forEach(inp => { if (document.activeElement !== inp) inp.value = sp[inp.dataset.key]; });
  box.querySelectorAll('[data-out]').forEach(o => { o.textContent = FMT[o.dataset.out](sp[o.dataset.out]); });
  box.querySelector('[data-mute]').checked = sp.muted;
}

function refreshListRow(sp) {
  const i = st.speakers.indexOf(sp), row = $('spList').children[i];
  if (!row) return;
  row.children[1].textContent = sp.name.toUpperCase();
  row.children[2].textContent = `${sp.channel === 'LR' ? 'L+R' : sp.channel} · ${SHORT[sp.band]} · ${sp.az}°`;
  $('sceneName').textContent = st.scene;
  document.querySelectorAll('.tile').forEach(t => t.classList.remove('on'));
}

// ---------- Eventos ----------

const map = new Map3D($('map'), {
  onSelect: id => { if (id !== selected) { selected = id; render(); } },
  onMove: (id, az, dist) => updateSpeaker(id, s => { s.az = az; s.dist = dist; }),
});
setInterval(() => map.set({ level }), 50);

$('btnCapture').onclick = captureTab;
$('btnFile').onclick = () => $('file').click();
$('file').onchange = e => { const f = e.target.files[0]; if (f) playFile(f); e.target.value = ''; };
$('power').onchange = e => { st.power = e.target.checked; commit({ rebuild: false }); };
$('eqOn').onchange = e => { st.eqOn = e.target.checked; commit({ rebuild: false }); };
$('spatialOn').onchange = e => { st.spatialOn = e.target.checked; commit({ rebuild: false }); };
$('sceneOn').onchange = e => { st.sceneOn = e.target.checked; commit({ rebuild: false }); };
$('strength').oninput = e => { st.strength = +e.target.value / 100; commit({ rebuild: false }); };
$('width').oninput = e => { st.width = +e.target.value / 100; commit({ rebuild: false }); };
$('crossfeed').oninput = e => { st.crossfeed = +e.target.value / 100; commit({ rebuild: false }); };
$('roomOn').onchange = e => { st.room.enabled = e.target.checked; commit({ rebuild: false }); };
$('height').oninput = e => { st.room.height = +e.target.value / 10; commit({ rebuild: false }); };
$('mix').oninput = e => { st.room.mixDB = +e.target.value; commit({ rebuild: false }); };
document.querySelectorAll('[data-room]').forEach(g => g.querySelectorAll('button').forEach(b =>
  b.onclick = () => { st.room[g.dataset.room] = b.dataset.v === '1'; commit({ rebuild: false }); }));
$('addSp').onclick = () => {
  if (st.speakers.length >= MAX_SOURCES) return;
  const sp = { ...S('NUEVO', 'full', 'LR', 0, 0, 1.5), id: uid() };
  st.speakers.push(sp); selected = sp.id; markCustom(); commit();
};
$('bounces').onclick = e => { map.showBounces = !map.showBounces; e.target.classList.toggle('on', map.showBounces); };
document.querySelectorAll('[data-view]').forEach(b => b.onclick = () => map.view(b.dataset.view));
document.querySelectorAll('[data-zoom]').forEach(b => b.onclick = () => map.zoom(+b.dataset.zoom));
window.addEventListener('resize', drawCurve);

drawLogo();
buildEQ();
render();
if (!navigator.mediaDevices?.getDisplayMedia) {
  hint('Este navegador no puede capturar el audio de otras pestañas (Safari y Firefox no lo permiten). Usá Chrome o Edge de escritorio, o probá con <b>ARCHIVO</b>.', true);
}
