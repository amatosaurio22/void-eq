// VOID EQ — versión web. Captura el audio de otra pestaña y lo procesa con el mismo DSP que la app de Mac.
import { BANDS, MAX_SOURCES, eqResponseDB, preampDB, roomGeometry, parseHRTF, parseAutoEq, VoidDSP } from './dsp.js';
import { Map3D, SHORT } from './map3d.js';
import { SCENES, ROOM_DEFAULTS, sceneNamed, migrateScene } from './scenes.js';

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

const S = (name, band, channel, az, el = 0, dist = 1.2, gainDB = 0) => ({ name, band, channel, az, el, dist, gainDB, muted: false, aim: 0 });
const CUSTOM = 'PERSONALIZADA';
const withIds = list => list.map(s => ({ ...s, id: uid() }));

const OPTIONS = [
  { key: 'hrtf', title: 'HRTF MEDIDAS', text: 'Cabeza y orejas reales (SADIE II, U. de York) en vez de la esfera' },
  { key: 'directivity', title: 'DIRECTIVIDAD DE PARLANTES', text: 'Los agudos salen hacia donde apunta cada parlante; los rebotes salen más opacos' },
  { key: 'distanceCues', title: 'DISTANCIA REAL', text: 'Lejos: menos agudos (aire). Cerca de 1 m: el oído de ese lado recibe más' },
  { key: 'binauralTail', title: 'COLA BINAURAL', text: 'La reverb llega a los dos oídos como en una cabeza real: graves juntos, agudos separados' },
  { key: 'headphoneEQ', title: 'CORRECCIÓN XM5', text: 'Aplana la respuesta de los Sony WH-1000XM5 (AutoEq, 10 filtros)' },
];
const DEFAULTS = {
  v: 2, power: true, eqOn: true, gains: [...EQ_PRESETS.PLANO], preset: 'PLANO',
  spatialOn: true, width: 1, crossfeed: 0.3, strength: 1, sceneOn: true,
  scene: 'MINI CINE 5.1', decor: 'MINI CINE 5.1', speakers: withIds(sceneNamed('MINI CINE 5.1').speakers),
  room: { ...ROOM_DEFAULTS, ...sceneNamed('MINI CINE 5.1').room, enabled: true },
  hrtf: false, directivity: false, distanceCues: false, binauralTail: false, headphoneEQ: false,
};
const KEY = 'voideq.web.v1';
let st;
try { st = { ...structuredClone(DEFAULTS), ...JSON.parse(localStorage.getItem(KEY) || '{}') }; } catch { st = structuredClone(DEFAULTS); }
st.room = { ...ROOM_DEFAULTS, ...st.room };
st.room.height = Math.max(2.2, Math.min(8, st.room.height));
st.speakers.forEach(sp => { sp.aim ??= 0; });
if (!(st.v >= 2)) { st.scene = migrateScene(st.scene); st.decor = st.scene; st.v = 2; }   // ajustes de antes de las escenas grandes
let selected = null;

// ---------- Audio ----------

let ctx = null, node = null, srcNode = null, stream = null, mediaEl = null, level = 0;

function dspParams() {
  return {
    bypass: !st.power, eqOn: st.eqOn, gains: st.gains, spatialOn: st.spatialOn, width: st.width,
    crossfeed: st.crossfeed, strength: st.strength ?? 1, sceneOn: st.sceneOn, speakers: st.speakers.slice(0, MAX_SOURCES), room: st.room,
    hrtf: st.hrtf && !!res.hrtf, directivity: st.directivity, distanceCues: st.distanceCues, binauralTail: st.binauralTail,
    headphoneEQ: st.headphoneEQ && !!res.xm5, hpFilters: res.xm5,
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
  await resReady;
  if (res.hrtf) node.port.postMessage({ hrtf: res.hrtf });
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

// ---------- Recursos (HRTF y corrección XM5) ----------

const res = { hrtf: null, xm5: null };
const resReady = Promise.all([
  fetch('res/hrtf-sadie-d2.bin').then(r => r.ok ? r.arrayBuffer() : null).then(b => { res.hrtf = b && parseHRTF(b); }).catch(() => {}),
  fetch('res/autoeq-sony-wh-1000xm5.txt').then(r => r.ok ? r.text() : null).then(t => { res.xm5 = t && parseAutoEq(t); }).catch(() => {}),
]);

// ---------- Opciones avanzadas y su consumo ----------

let costs = null;

function buildOptions() {
  const box = $('options');
  box.innerHTML = OPTIONS.map(o => `
    <div class="opt" data-opt="${o.key}">
      <div><b>${o.title}</b><small>${o.text}</small><em data-cost></em></div>
      <label class="toggle"><input type="checkbox"><span></span></label>
    </div>`).join('');
  box.querySelectorAll('.opt').forEach(row => {
    row.querySelector('input').onchange = e => { st[row.dataset.opt] = e.target.checked; commit(); };
  });
}

function renderOptions() {
  document.querySelectorAll('.opt').forEach(row => {
    const k = row.dataset.opt, available = k === 'hrtf' ? !!res.hrtf : k === 'headphoneEQ' ? !!res.xm5 : true;
    row.querySelector('input').checked = !!st[k] && available;
    row.classList.toggle('disabled', !available);
    const c = costs?.[k];
    row.querySelector('[data-cost]').textContent = !available ? 'NO SE PUDO CARGAR'
      : c == null ? 'CONSUMO: MIDIENDO…' : `CONSUMO: +${c.toFixed(1)}% DE UN NÚCLEO${c >= 3 ? ' · PESADO' : ''}`;
  });
  $('costBase').textContent = costs ? `BASE ${costs.base.toFixed(1)}% CPU` : '';
}

/** Mide cuánto procesador agrega cada opción: 1 s de audio con la escena actual en un motor aparte. */
function measureCosts() {
  const sr = ctx?.sampleRate ?? 48000, N = 128, len = sr;
  const L = new Float32Array(len), R = new Float32Array(len), oL = new Float32Array(N), oR = new Float32Array(N);
  for (let i = 0; i < len; i++) { L[i] = Math.random() - 0.5; R[i] = Math.random() - 0.5; }
  const base = { ...dspParams(), bypass: false, spatialOn: true, sceneOn: true, room: { ...st.room, enabled: true },
    hrtf: false, directivity: false, distanceCues: false, binauralTail: false, headphoneEQ: false };
  const time = p => {
    let best = Infinity;
    for (let pass = 0; pass < 3; pass++) {
      const d = new VoidDSP(sr);
      if (p.hrtf) d.setHRTF(res.hrtf);
      d.setParams(p);
      const t0 = performance.now();
      for (let i = 0; i < len; i += N) d.process(L.subarray(i, i + N), R.subarray(i, i + N), oL, oR, N);
      best = Math.min(best, performance.now() - t0);
    }
    return best / 10;     // ms por segundo de audio → % de un núcleo
  };
  const b = time(base);
  costs = { base: b };
  for (const o of OPTIONS) {
    if ((o.key === 'hrtf' && !res.hrtf) || (o.key === 'headphoneEQ' && !res.xm5)) continue;
    costs[o.key] = Math.max(0, time({ ...base, [o.key]: true }) - b);
  }
  renderOptions();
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
  $('rwidth').value = st.room.width * 2; $('rwidthV').textContent = `${st.room.width.toFixed(1)} M`;
  $('rlength').value = st.room.length * 2; $('rlengthV').textContent = `${st.room.length.toFixed(1)} M`;
  $('height').value = Math.round(st.room.height * 10); $('heightV').textContent = `${st.room.height.toFixed(1)} M`;
  const rf = st.room.reflectivity;
  $('refl').value = Math.round(rf * 100); $('reflV').textContent = rf <= 0.001 ? 'MUERTA' : rf >= 0.999 ? 'MUY VIVA' : `${Math.round(rf * 100)}%`;
  const geo = roomGeometry(st.room, st.speakers.filter(s => !s.muted));
  $('roomNote').textContent = geo.grown
    ? `LA SALA QUEDA DE ${(geo.W * 2).toFixed(1)} × ${(geo.L * 2).toFixed(1)} M PARA QUE ENTREN LOS PARLANTES`
    : '6 REFLEXIONES TEMPRANAS POR PARLANTE (FUENTES IMAGEN) + COLA DIFUSA FDN';
  $('roomNote').classList.toggle('warn', geo.grown);
  renderOptions();
  $('mix').value = st.room.mixDB; $('mixV').textContent = `${st.room.mixDB} DB`;
  document.querySelectorAll('[data-room]').forEach(g => g.querySelectorAll('button').forEach(b =>
    b.classList.toggle('on', +b.dataset.v === +st.room[g.dataset.room])));
  $('roomCtl').classList.toggle('disabled', !st.room.enabled);
  drawCurve();
  map.set({ speakers: st.speakers, selected, room: st.room.enabled ? st.room : null, props: sceneNamed(st.decor)?.props ?? [],
            aimOn: st.directivity, enabled: st.power && st.spatialOn && st.sceneOn });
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
    t.onclick = () => {
      st.speakers = withIds(sc.speakers); st.scene = sc.name; st.decor = sc.name; st.sceneOn = true; selected = null;
      st.room = { ...ROOM_DEFAULTS, ...sc.room, enabled: st.room.enabled };
      commit();
    };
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
  sp.aim = Math.max(-90, Math.min(90, sp.aim ?? 0));
  if (st.scene !== CUSTOM) rebuild = true;   // redibuja las miniaturas de escenas una vez
  markCustom();
  commit({ rebuild });
  if (!rebuild) { refreshInspectorValues(sp); refreshListRow(sp); }
}

function slider(label, key, min, max, step, fmt) {
  return `<div class="slider"><div class="sl-head"><span>${label}</span><b data-out="${key}"></b></div>
    <input type="range" data-key="${key}" min="${min}" max="${max}" step="${step}"></div>`;
}
const FMT = { az: v => `${v}°`, el: v => `${v}°`, dist: v => `${v.toFixed(1)} M`, gainDB: v => `${v > 0 ? '+' : ''}${v} DB`,
  aim: v => v === 0 ? 'AL OYENTE' : `${v > 0 ? '+' : ''}${v}°` };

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
    <div class="${st.directivity ? '' : 'disabled'}" title="Prendé DIRECTIVIDAD en AVANZADO">${slider('ORIENTACIÓN', 'aim', -90, 90, 5)}</div>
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
$('rwidth').oninput = e => { st.room.width = +e.target.value / 2; commit({ rebuild: false }); };
$('rlength').oninput = e => { st.room.length = +e.target.value / 2; commit({ rebuild: false }); };
$('refl').oninput = e => { st.room.reflectivity = +e.target.value / 100; commit({ rebuild: false }); };
$('measure').onclick = () => measureCosts();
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
buildOptions();
render();
resReady.then(() => { renderOptions(); setTimeout(measureCosts, 300); });
if (!navigator.mediaDevices?.getDisplayMedia) {
  hint('Este navegador no puede capturar el audio de otras pestañas (Safari y Firefox no lo permiten). Usá Chrome o Edge de escritorio, o probá con <b>ARCHIVO</b>.', true);
}
