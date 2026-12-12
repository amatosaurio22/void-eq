// VOID EQ — escenas predeterminadas (igual que SpatialScenePreset en la app de Mac):
// parlantes, sala (tamaño, techo, materiales, rebote) y decorado del mapa 3D (no suena).
// Decorado: [tipo, [x, y, z], [x, y, z]] en metros, oyente en el origen, piso en y = −1.1, frente hacia −z.
// Tipos: box (mueble, aristas), panel (pantalla/monitor), keys (teclado), faders (consola), line.

const S = (name, band, channel, az, el = 0, dist = 1.2, gainDB = 0) => ({ name, band, channel, az, el, dist, gainDB, muted: false, aim: 0 });
const F = -1.1;
const V = (x, y, z) => [x, y, z];

export const ROOM_DEFAULTS = {
  enabled: true, width: 5, length: 6, height: 2.7, vaulted: false, carpet: true, furnished: true, reflectivity: 0.5, mixDB: -14,
};

const room = (width, length, height, o = {}) => ({
  width, length, height, vaulted: false, carpet: true, furnished: true, reflectivity: 0.5, mixDB: -14, ...o,
});

// ---------- Decorados ----------

const couch = (z = 0.45, w = 0.95) => [
  ['box', V(-w, F, z), V(w, F + 0.45, z + 0.8)], ['box', V(-w, F + 0.45, z + 0.6), V(w, F + 0.9, z + 0.8)],
];
const tv = (z, w = 0.65) => [
  ['box', V(-w - 0.3, F, z - 0.45), V(w + 0.3, F + 0.5, z)],
  ['panel', V(-w, F + 0.75, z - 0.2), V(w, F + 0.75 + w * 1.1, z - 0.2)],
];

const livingProps = [...couch(), ...tv(-2.1),
  ['box', V(-0.45, F, -0.95), V(0.45, F + 0.4, -0.45)],             // mesa ratona
  ['box', V(2.0, F, -1.2), V(2.2, F + 1.9, 0.4)],                   // biblioteca
];

const studioProps = [
  ['box', V(-0.9, F, -0.95), V(0.9, F + 0.75, -0.25)],              // escritorio
  ['faders', V(-0.5, F + 0.75, -0.62), V(0.5, F + 0.82, -0.3)],     // consola
  ['box', V(-0.5, F + 0.75, -0.62), V(0.5, F + 0.82, -0.3)],
  ['panel', V(-0.32, F + 0.95, -0.88), V(0.32, F + 1.3, -0.88)],    // monitor de PC
  ['line', V(0, F + 0.75, -0.9), V(0, F + 0.95, -0.9)],
  ['box', V(-0.36, F + 0.75, -0.93), V(0.36, F + 0.77, -0.84)],
  ['box', V(-1.35, F, -0.65), V(-1.0, F + 0.78, 0.65)],             // órgano de costado
  ['keys', V(-1.3, F + 0.78, -0.6), V(-1.05, F + 0.82, 0.6)],
  ['box', V(-1.35, F + 0.82, -0.65), V(-1.3, F + 1.15, 0.65)],      // atril
  ['box', V(1.05, F, -0.4), V(1.5, F + 1.2, 0.2)],                  // rack
  ['faders', V(1.08, F + 0.5, -0.38), V(1.08, F + 1.1, 0.18)],
  ['box', V(-0.3, F, 0.05), V(0.3, F + 0.48, 0.55)],                // silla
  ['box', V(-0.3, F + 0.48, 0.45), V(0.3, F + 1.0, 0.55)],
];

const miniCinemaProps = [...couch(),
  ['box', V(-1.3, F, -2.75), V(1.3, F + 0.45, -2.4)],
  ['panel', V(-1.15, F + 0.7, -2.6), V(1.15, F + 2.0, -2.6)],       // TV grande
  ['box', V(-0.45, F, -0.95), V(0.45, F + 0.4, -0.45)],
];

const cinemaProps = (() => {
  const p = [['panel', V(-5.2, F + 1.4, -9.7), V(5.2, F + 5.8, -9.7)],            // pantalla
    ['box', V(-6.8, F, -9.9), V(6.8, F + 0.9, -8.4)]];                            // escenario bajo
  for (let z = -6.0; z <= 8.0 + 1e-9; z += 1.1) {                                 // butacas en pendiente
    const rise = Math.max(0, (z + 2) * 0.12);
    p.push(['box', V(-5.5, F + rise, z), V(5.5, F + rise + 0.45, z + 0.55)]);
    p.push(['box', V(-5.5, F + rise + 0.45, z + 0.5), V(5.5, F + rise + 1.0, z + 0.6)]);
  }
  p.push(['box', V(-0.8, F + 2.8, 8.9), V(0.8, F + 3.6, 9.9)]);                  // cabina de proyección
  return p;
})();

const clubProps = [
  ['box', V(-1.4, F, -3.3), V(1.4, F + 1.05, -2.6)],                // cabina del DJ
  ['faders', V(-0.4, F + 1.05, -3.2), V(0.4, F + 1.1, -2.75)],
  ['panel', V(-1.3, F + 1.06, -3.15), V(-0.6, F + 1.06, -2.7)],     // bandejas
  ['panel', V(0.6, F + 1.06, -3.15), V(1.3, F + 1.06, -2.7)],
  ['box', V(-4.2, F, 4.6), V(4.2, F + 1.1, 5.4)],                   // barra
  ['line', V(-4.8, F + 3.6, -3.5), V(4.8, F + 3.6, -3.5)],          // truss de luces
  ['line', V(-4.8, F + 3.6, 3.5), V(4.8, F + 3.6, 3.5)],
];

const miniStageProps = [
  ['box', V(-3.0, F, -4.6), V(3.0, F + 0.6, -2.0)],                 // tarima
  ['line', V(0, F + 0.6, -2.4), V(0, F + 2.1, -2.4)],               // micrófono
  ['box', V(-1.2, F + 0.6, -4.2), V(-0.2, F + 1.0, -3.4)],          // batería
  ['line', V(-3.8, F + 4.0, -3.0), V(3.8, F + 4.0, -3.0)],
];

const stageProps = [
  ['box', V(-7.0, F, -9.8), V(7.0, F + 1.2, -4.4)],                 // escenario
  ['box', V(-2.0, F + 1.2, -8.8), V(2.0, F + 1.7, -6.8)],           // tarima de batería
  ['line', V(0, F + 1.2, -5.0), V(0, F + 2.8, -5.0)],               // micrófono
  ['line', V(-7.5, F, -4.4), V(-7.5, F + 7.0, -4.4)],               // torres y truss
  ['line', V(7.5, F, -4.4), V(7.5, F + 7.0, -4.4)],
  ['line', V(-7.5, F + 7.0, -4.4), V(7.5, F + 7.0, -4.4)],
  ['line', V(-7.5, F + 7.0, -9.6), V(7.5, F + 7.0, -9.6)],
  ['panel', V(-4.5, F + 3.2, -9.85), V(4.5, F + 6.2, -9.85)],       // pantalla LED
  ['box', V(-1.6, F, 6.0), V(1.6, F + 1.1, 7.6)],                   // mesa de sonido
  ['faders', V(-1.4, F + 1.1, 6.2), V(1.4, F + 1.15, 7.4)],
];

// ---------- Escenas ----------

export const SCENES = [
  { name: 'ESTÉREO 2.1', detail: 'Living · 4.5 × 5.5 m', room: room(4.5, 5.5, 2.6), props: livingProps,
    speakers: [S('L', 'full', 'L', -30), S('R', 'full', 'R', 30), S('SUB', 'sub', 'LR', 0, -20, 1.5)] },
  { name: 'ESTUDIO', detail: 'Pieza chica · 3.2 × 3.8 m', room: room(3.2, 3.8, 2.5, { reflectivity: 0.3, mixDB: -16 }), props: studioProps,
    speakers: [S('L', 'full', 'L', -30, 0, 0.8), S('R', 'full', 'R', 30, 0, 0.8), S('SUB', 'sub', 'LR', 0, -15, 1.0, -3)] },
  { name: 'MINI CINE 5.1', detail: 'Home theater · 5 × 6 m', room: room(5, 6, 2.7), props: miniCinemaProps,
    speakers: [S('FL', 'full', 'L', -30), S('C', 'full', 'LR', 0, 0, 1.2, -3), S('FR', 'full', 'R', 30),
      S('SL', 'full', 'L', -110, 10, 1.2, -3), S('SR', 'full', 'R', 110, 10, 1.2, -3), S('LFE', 'sub', 'LR', 0, -20, 1.6)] },
  { name: 'CINE', detail: 'Sala grande 7.1 · 14 × 20 m', room: room(14, 20, 7, { carpet: false, reflectivity: 0.35, mixDB: -15 }), props: cinemaProps,
    speakers: [S('FL', 'full', 'L', -22, 6, 8), S('C', 'full', 'LR', 0, 8, 8, -3), S('FR', 'full', 'R', 22, 6, 8),
      S('SL', 'full', 'L', -95, 25, 6, -4), S('SR', 'full', 'R', 95, 25, 6, -4),
      S('BL', 'full', 'L', -145, 25, 7, -5), S('BR', 'full', 'R', 145, 25, 7, -5), S('LFE', 'sub', 'LR', 0, -5, 8)] },
  { name: 'ENVOLVENTE 7.1', detail: 'Rodeado · 6 × 7 m', room: room(6, 7, 2.8), props: [...couch(), ...tv(-2.9, 0.9)],
    speakers: [S('FL', 'full', 'L', -30), S('C', 'full', 'LR', 0, 0, 1.2, -3), S('FR', 'full', 'R', 30),
      S('SL', 'full', 'L', -90, 8, 1.2, -4), S('SR', 'full', 'R', 90, 8, 1.2, -4), S('BL', 'full', 'L', -150, 12, 1.2, -6),
      S('BR', 'full', 'R', 150, 12, 1.2, -6), S('LFE', 'sub', 'LR', 0, -20, 1.6)] },
  { name: 'CLUB', detail: 'Pista · 10 × 12 m', room: room(10, 12, 4, { carpet: false, furnished: false, reflectivity: 0.65, mixDB: -13 }), props: clubProps,
    speakers: [S('TOP L', 'tweeter', 'L', -40, 28, 2.6), S('TOP R', 'tweeter', 'R', 40, 28, 2.6),
      S('MID L', 'mid', 'L', -40, 10, 2.6), S('MID R', 'mid', 'R', 40, 10, 2.6), S('LOW L', 'woofer', 'L', -40, -8, 2.6),
      S('LOW R', 'woofer', 'R', 40, -8, 2.6), S('SUB L', 'sub', 'LR', -18, -25, 2.0), S('SUB R', 'sub', 'LR', 18, -25, 2.0)] },
  { name: 'MINI ESCENARIO', detail: 'Bar en vivo · 8 × 10 m',
    room: room(8, 10, 4.5, { vaulted: true, carpet: false, furnished: false, reflectivity: 0.6, mixDB: -12 }), props: miniStageProps,
    speakers: [S('PA L', 'full', 'L', -45, 12, 3), S('VOZ', 'mid', 'LR', 0, 4, 2.6), S('PA R', 'full', 'R', 45, 12, 3),
      S('SUB', 'sub', 'LR', 0, -22, 2.8), S('SALA L', 'full', 'L', -135, 30, 3, -9), S('SALA R', 'full', 'R', 135, 30, 3, -9)] },
  { name: 'ESCENARIO', detail: 'Estadio cubierto · 16 × 20 m',
    room: room(16, 20, 8, { vaulted: true, carpet: false, furnished: false, reflectivity: 0.7, mixDB: -11 }), props: stageProps,
    speakers: [S('PA L', 'full', 'L', -38, 18, 9), S('VOZ', 'mid', 'LR', 0, 6, 7), S('PA R', 'full', 'R', 38, 18, 9),
      S('SUB L', 'sub', 'LR', -12, -6, 7.5), S('SUB R', 'sub', 'LR', 12, -6, 7.5),
      S('DELAY L', 'full', 'L', -70, 30, 5, -6), S('DELAY R', 'full', 'R', 70, 30, 5, -6), S('PÚBLICO', 'full', 'LR', 180, 20, 6, -12)] },
];

export const sceneNamed = name => SCENES.find(s => s.name === name);

/** Nombres de antes de las versiones grandes; solo para ajustes guardados sin versión. */
export const migrateScene = name => ({ 'CINE 5.1': 'MINI CINE 5.1', ESCENARIO: 'MINI ESCENARIO' }[name] ?? name);

/** Directividad por banda (igual que VirtualSpeaker.beam): cuanto más agudo, más angosto. */
export const BEAM = { sub: 0, woofer: 0, mid: 0.6, full: 1.2, tweeter: 1.6 };
