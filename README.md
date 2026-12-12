# VOID EQ

App de macOS (14.4+) que ecualiza y espacializa **todo el audio del sistema** para auriculares, con estética Nothing: negro, dot-matrix, rojo `#D71921`, tipografía mono.

![VOID EQ — pantalla principal](docs/img/main.png)

- **EQ de 10 bandas** con preamp automático para no saturar.
- **Espacial**: crossfeed, ancho estéreo y parlantes virtuales fijos en el espacio.
- **Escena 3D**: hasta 8 parlantes virtuales (sub / woofer / medios / agudos / rango completo) con escenas listas: Estéreo 2.1, Estudio, Cine 5.1, Envolvente 7.1, Club y Escenario.
- **Acústica de sala**: ancho y largo (3 × 3 a 16 × 20 m), alto de techo, techo plano o bombé, piso duro o alfombra, sala vacía o amueblada, y **REBOTE** (de sala muerta a muy viva).
- **Head tracking** con AirPods o Sony WH-1000XM5: los parlantes quedan quietos en la sala cuando girás la cabeza.
- **Modelo de cabeza** (sombra de Brown–Duda + ITD de Woodworth) con **INTENSIDAD 3D** de 0 a 200 %, y calibración del head tracking.
- **Opciones avanzadas**, cada una con su consumo de CPU medido en tu Mac: HRTF medidas (SADIE II), directividad de parlantes, distancia real, cola binaural, predicción de giro y corrección para Sony WH-1000XM5 (AutoEq). Ver [Opciones avanzadas](#opciones-avanzadas-editor-3d--05-avanzado).
- **Sin saturar ni chasquear**: nivel de escena por suma coherente, limitador a −1 dBFS y todos los cambios (parlantes, sala, giro) se deslizan.
- **Barra de menús**: una versión mínima (encendido, presets, espacial, escena 3D, head tracking) con botones para abrir la ventana grande o el mapa 3D. Si cerrás la ventana, la app sigue procesando desde ahí.

<img src="docs/img/menubar.png" width="320" alt="VOID EQ en la barra de menús">

**▶ Versión web:** [amatosaurio22.github.io/void-eq](https://amatosaurio22.github.io/void-eq/). Procesa el audio de otra pestaña de Chrome o Edge (YouTube, Spotify web…) con el mismo motor: EQ, escenas con su sala y decorado, modelo de cabeza, acústica de sala con tamaño y rebote, y las opciones avanzadas (HRTF, directividad, distancia real, cola binaural, corrección XM5); sin head tracking. Ver [Versión web](#versión-web).

> El head tracking de los Sony WH-1000XM5 funciona gracias a **[Sony Head Tracker](https://github.com/NicholasSlattery/sony-head-tracker)** de **[Nicholas Slattery](https://github.com/NicholasSlattery)** (licencia MIT). Ver [Créditos](#créditos).

![Editor de escena 3D con la sala](docs/img/scene-editor.png)

| Estéreo 2.1 | Envolvente 7.1 | Escenario (techo bombé) |
|---|---|---|
| ![](docs/img/map-stereo.png) | ![](docs/img/map-71.png) | ![](docs/img/map-stage.png) |

---

## Cómo funciona

![Flujo de señal](docs/img/flow.svg)

Todo el procesamiento ocurre en el callback de Core Audio, muestra por muestra, con buffers preasignados: **en el hilo de audio no se reserva memoria, no se bloquea y no se hacen cuentas caras**. La interfaz calcula los coeficientes y la geometría de la sala, los deja en un buffer "pendiente" bajo un `os_unfair_lock`, y el hilo de audio los toma con `trylock` al principio de cada buffer. Si el lock está ocupado, sigue con los valores anteriores.

### 1. Captura del audio del sistema

Se usa la API de *process taps* de Core Audio (macOS 14.2+):

1. `CATapDescription` captura la mezcla estéreo de todos los procesos **menos el propio** (si no, la app se escucharía a sí misma y habría realimentación).
2. `AudioHardwareCreateProcessTap` crea el tap, que se mete en un *aggregate device* privado junto con la salida actual.
3. Un `IOProc` recibe la entrada del tap y escribe la salida procesada. El tap silencia el audio original, así que solo se escucha la versión procesada.

### 2. Ecualizador

Diez filtros *biquad* de Robert Bristow-Johnson (RBJ Audio EQ Cookbook) en cascada: 31 Hz y 16 kHz son *shelving* y el resto son *peaking*, con $Q = 1.41$.

$$A = 10^{G/40},\qquad \omega_0 = \frac{2\pi f_0}{f_s},\qquad \alpha = \frac{\sin\omega_0}{2Q}$$

**Peaking:**

$$b_0 = 1+\alpha A,\quad b_1 = -2\cos\omega_0,\quad b_2 = 1-\alpha A,\quad a_0 = 1+\frac{\alpha}{A},\quad a_1 = -2\cos\omega_0,\quad a_2 = 1-\frac{\alpha}{A}$$

**Low shelf** (pendiente $S=1 \Rightarrow \alpha = \tfrac{\sin\omega_0}{2}\sqrt2$, y $c=\cos\omega_0$):

$$b_0 = A\big[(A{+}1)-(A{-}1)c+2\sqrt A\,\alpha\big],\quad b_1 = 2A\big[(A{-}1)-(A{+}1)c\big],\quad b_2 = A\big[(A{+}1)-(A{-}1)c-2\sqrt A\,\alpha\big]$$
$$a_0 = (A{+}1)+(A{-}1)c+2\sqrt A\,\alpha,\quad a_1 = -2\big[(A{-}1)+(A{+}1)c\big],\quad a_2 = (A{+}1)+(A{-}1)c-2\sqrt A\,\alpha$$

El high shelf es el mismo con los signos de $c$ invertidos. Todos los coeficientes se normalizan por $a_0$ y se ejecutan en **forma directa II transpuesta**, que es numéricamente estable en `Float`:

$$y = b_0x + z_1,\qquad z_1 \leftarrow b_1x - a_1y + z_2,\qquad z_2 \leftarrow b_2x - a_2y$$

**Preamp automático.** Se evalúa la respuesta total en 129 frecuencias logarítmicas entre 20 Hz y 20 kHz, y se baja la ganancia de entrada en el pico. Así ningún boost puede clippear:

$$P_{\text{dB}} = -\max\Big(0,\ \max_f \sum_{b=1}^{10} 20\log_{10}\big|H_b(e^{j2\pi f/f_s})\big|\Big)$$

### 3. Crossfeed

En parlantes reales, cada oído también escucha el parlante opuesto, más tarde y con menos agudos. El crossfeed imita eso: al canal opuesto se le pasa un pasabajos de un polo a 700 Hz y se lo retrasa 0.3 ms.

$$\ell[n] = \ell[n-1] + a\,(x[n]-\ell[n-1]),\qquad a = 1-e^{-2\pi\cdot 700/f_s}$$
$$L' = \frac{L + c\,\ell_R[n-D]}{1+c/2},\qquad R' = \frac{R + c\,\ell_L[n-D]}{1+c/2},\qquad D = 0.3\,\text{ms}$$

### 4. Ancho estéreo (mid/side)

$$M = \tfrac{L+R}{2},\qquad S = \tfrac{L-R}{2}\cdot w,\qquad L = M+S,\quad R = M-S$$

### 5. Escena 3D: parlantes virtuales

Cada parlante virtual toma el canal L, el R o la suma L+R, y se queda con su banda mediante un **crossover Linkwitz-Riley de 4.º orden** (dos Butterworth de 2.º orden, $Q = 1/\sqrt2$, en serie):

| Banda | Rango |
|---|---|
| Completo | 100 Hz – 20 kHz |
| Subwoofer | 20 – 100 Hz |
| Woofer | 100 – 500 Hz |
| Medios | 500 Hz – 3 kHz |
| Agudos | 3 – 20 kHz |

**Ganancia y distancia.** $g = 10^{G_{\text{dB}}/20}\cdot\min(1,\ 1.2/d)$, o sea que la ley inversa de la distancia empieza a pesar a partir de 1.2 m.

**Normalización de energía.** Para que una escena de 8 parlantes no suene más fuerte que una de 2, cada fuente se pondera por la fracción del espectro (en octavas) que cubre:

$$E_{L,R} = \sum_i g_i^2\,\frac{\log_2(f_{hi}/f_{lo})}{\log_2(1000)}\ \ (\times\tfrac12 \text{ si la fuente es L+R}),\qquad g_i \leftarrow \frac{g_i}{\sqrt{\max(1,E_L,E_R)}}$$

#### Rotación de cabeza

![Head tracking](docs/img/head.svg)

La dirección de cada parlante se pasa a un vector unitario. Ejes: $+x$ a la derecha, $+y$ arriba, $-z$ al frente.

$$\vec v = (\sin\theta\cos\phi,\ \sin\phi,\ -\cos\theta\cos\phi)$$

Para que el parlante quede **quieto en la sala**, se le aplica la rotación **inversa** de la cabeza (yaw, después pitch, después roll, todos con signo negativo):

$$\vec v' = R_{\text{roll}}(-r)\,R_{\text{pitch}}(-p)\,R_{\text{yaw}}(-y)\,\vec v,\qquad \theta' = \mathrm{atan2}(v'_x, -v'_z),\qquad \phi' = \arcsin v'_y$$

## Opciones avanzadas (editor 3D → 05 AVANZADO)

<img src="docs/img/advanced.png" width="372" alt="Panel 05 AVANZADO con el consumo medido de cada opción">

Vienen apagadas. Cada una muestra cuánto CPU suma, **medido en tu Mac** con la escena que tenés (se procesa audio de prueba en una instancia aparte del DSP); arriba se ve el consumo en vivo.

| opción | qué hace | costo medido (8 parlantes + sala, M-series) |
|---|---|---|
| **DIRECTIVIDAD DE PARLANTES** | cada parlante tiene ORIENTACIÓN (−90…90°, 0 = te apunta; en el mapa se ve girado). Los agudos siguen el patrón $((1+\cos\theta)/2)^{b}$ con $b$ = 0 sub/woofer, 0.6 medios, 1.2 completo, 1.6 tweeter, aplicado como estante sobre el directo. Los rebotes salen del parlante en otra dirección: en el espacio imagen se espeja el eje contra cada superficie y se calcula su ángulo con la recta imagen → oyente, que baja la ganancia y el corte de agudos de ese rebote. Medido (completo a 30°, 8 kHz): 0° −1.5 dB, 45° −3.1 dB, 90° −8.6 dB; 200 Hz no cambia | ≈ 0 % (se calcula al mover un parlante, no por muestra) |
| **DISTANCIA REAL** | pasabajos de aire $f_c = 24\,000/d$ Hz (lejos suena más opaco), campo cercano debajo de 1 m (el oído de ese lado +2.4 dB, el otro −2.9 dB a 0.6 m) y hasta +4 dB de cerca | +0.02 % de un núcleo |
| **COLA BINAURAL** | la cola se arma en medio/lado: el lado se filtra debajo de 500 Hz (graves coherentes como en una cabeza real) y 4 allpass de Schroeder la difunden. Correlación L/R de la cola en graves: −0.36 → +0.76; agudos ≈ 0 | +0.07 % |
| **HRTF MEDIDAS** | reemplaza la esfera por respuestas medidas de una cabeza con orejas (SADIE II, sujeto D2, University of York, Apache 2.0). Cada fuente (y los dos parlantes en modo estéreo) se convuelve con 160 coeficientes por oído, interpolando las 4 direcciones más cercanas de una grilla de 5° × 10° y fundiendo filtro viejo y nuevo en cada bloque. INTENSIDAD 3D: debajo de 100 % mezcla hacia el filtro de frente, arriba suma la sombra del modelo de esfera | +0.6 % |
| **CORRECCIÓN SONY WH-1000XM5** | perfil de AutoEq (MIT): preamp −6.2 dB y 10 filtros que aplanan los auriculares; va al final, con o sin espacial | +0.07 % |
| **PREDICCIÓN DE GIRO** | estima la velocidad del giro y adelanta la escena hasta 50 ms (máx. ±15°); el suavizado baja de 90 a 45 ms | ≈ 0 % |

El campo cercano y el filtro de aire se deslizan como la posición: moviendo un parlante con las opciones prendidas el test de chasquidos sigue en ×1.2.

![Directividad de parlantes por tipo](docs/img/directivity.svg)

### Escenas predeterminadas

Cada escena trae sus parlantes, **su sala** (tamaño, techo, materiales, rebote) y **su decorado** en el mapa 3D (solo visual, no suena):

| escena | sala | decorado |
|---|---|---|
| ESTÉREO 2.1 | living 4.5 × 5.5 m | sillón, TV, mesa ratona, biblioteca |
| ESTUDIO | pieza chica 3.2 × 3.8 m, seca | escritorio con consola, monitor de PC, órgano de costado, rack, silla |
| MINI CINE 5.1 | home theater 5 × 6 m | sillón y TV grande |
| CINE | sala 14 × 20 m, techo 7 m, 7.1 a 6–8 m | pantalla, filas de butacas en pendiente, cabina de proyección |
| ENVOLVENTE 7.1 | 6 × 7 m | sillón y TV |
| CLUB | pista 10 × 12 m, piso duro | cabina de DJ, barra, truss de luces |
| MINI ESCENARIO | bar en vivo 8 × 10 m, bóveda | tarima, batería, micrófono |
| ESCENARIO | estadio cubierto 16 × 20 m, PA a 9 m, delays y público | escenario con truss, pantalla LED, mesa de sonido |

![Estudio](docs/img/map-studio.png)
![Cine](docs/img/map-cinema.png)
![Escenario](docs/img/map-arena.png)

### Tamaño y rebote de la sala

Los parlantes van de **0.5 a 10 m** (antes el tope era 3 m). El nivel sigue $1/d$ pero **relativo al parlante más cercano** (mínimo 1.2 m): alejar toda la escena no la vuelve inaudible; lo que cambia es la proporción entre parlantes y, con sala, la relación directo/rebote (lejos suena más a sala, como en la realidad). Como lejos los rebotes llegan casi al nivel del directo, se atenúan con $\sqrt{\min(1,\,2.5/d)}$ para que alejar la escena no la suba de volumen. Medido a 1 kHz con sala: ambos parlantes a 1.2 m −3.7/−4.6 dB, ambos a 8 m −1.1/−1.8 dB. Los mapas dibujan la distancia en escala logarítmica.

**ANCHO** y **LARGO** fijan las paredes (la sala solo crece si un parlante quedaría afuera, y el editor lo avisa). **REBOTE** escala cuánto devuelve cada superficie (0.3× a 1.7×, tope 0.95), qué tan brillante vuelve (corte de absorción 0.6× a 1.4×) y el RT60 de la cola (0.4× a 1.6×, hasta 2.5 s). Las líneas de la cola y los rebotes se deslizan al cambiar el tamaño, así que se puede mover en vivo.

| sala | rebote | RT60 medido (T20 de la cola) |
|---|---|---|
| 4 × 5 m | 0 % (muerta) | 0.11 s |
| 5 × 6 m | 50 % | 0.14 s |
| 5 × 6 m | 100 % | 0.26 s |
| 16 × 20 m | 50 % | 1.01 s |
| 16 × 20 m | 100 % | 1.50 s |

### Nivel de la escena y saturación

Con música todos los parlantes reproducen casi lo mismo (sobre todo los graves) y en cada oído se suman en fase: normalizar por energía dejaba CINE 5.1 unos 6 dB por encima del audio sin procesar y saturaba. Ahora las ganancias también se limitan por la suma coherente en graves y medios ($\sum g \cdot 0.707 \le 1$), y a la salida hay un limitador enlazado (ataque instantáneo, liberación 150 ms, −1 dBFS) antes del soft clip. Con ruido grave fuerte a −1 dBFS: 53 210 muestras saturando → 0.

![Nivel de la escena CINE 5.1 antes y después](docs/img/saturation.svg)

## Cabeza esférica: sombra de agudos + ITD (modo por defecto)

En vez de convolucionar con HRTFs se usa el modelo de **cabeza esférica de Brown y Duda** (1998), que reproduce lo que hace la cabeza real: los **graves** la rodean y llegan casi iguales a los dos oídos, y la cabeza solo hace sombra sobre los **agudos**.

Con $x = \sin\theta'\cos\phi'$ (cuánto viene de la derecha), el ángulo entre la fuente y cada oído es $\vartheta_R = \arccos x$ y $\vartheta_L = \arccos(-x)$. Cada oído pasa por un estante de primer orden:

$$H(s) = \frac{1 + \alpha(\vartheta)\,\tau s}{1 + \tau s},\qquad \tau = \frac{a}{2c},\qquad \alpha(\vartheta) = \Big(1+\tfrac{\alpha_{\min}}{2}\Big) + \Big(1-\tfrac{\alpha_{\min}}{2}\Big)\cos\!\Big(\frac{\vartheta}{\vartheta_{\min}}\,\pi\Big)$$

con $a = 8.75$ cm, $\alpha_{\min} = 0.1$ y $\vartheta_{\min} = 150°$. En graves $H = 1$; en agudos $H = \alpha$: hasta −20 dB en el oído tapado. $\alpha$ se normaliza para que una fuente de frente quede plana, y el oído del lado de la fuente gana como mucho +6 dB. El estante se discretiza con la transformada bilineal.

**Desde atrás**, la oreja tapa los agudos: con $b = \max(0, -\cos\theta'\cos\phi')$ (1 = justo atrás), $\alpha \times (1 - 0.5\,b)$ y el nivel $\times(1 - 0.16\,b)$.

**ITD de Woodworth**, con $\varphi = \arcsin x$ el ángulo lateral:

$$\Delta t = \frac{a}{c}\,(\varphi + \sin\varphi)\quad(\approx 0.66\ \text{ms a } 90°)$$

**INTENSIDAD 3D** (0–200 %) escala el modelo: con $s$ la intensidad, los estantes y la atenuación de espalda se aplican en dB multiplicados por $k = 0.7\,s$ (o sea $\alpha^{k}$), y la ITD por $s$. Al 100 % los cambios de tono por ángulo quedan al 70 % del modelo físico, más suaves; al 200 %, al 140 %, para que se note más. En 0 % no hay efecto de cabeza. El giro de cabeza se suaviza con una constante de ~90 ms, siempre **por el camino corto** (de +179° a −179° son 2°, no 358°). Para que no haya salto al darse vuelta, nada escala el ángulo linealmente: **INTENSIDAD GIRO** $a$ usa $\theta - (1-a)\sin\theta$ (≈ $a\,\theta$ cerca del frente, exactamente ±180° atrás) y la **calibración** aplica su factor hasta 90° y de ahí se acomoda para llegar justo a ±180°. `VOIDEQ_DSPTEST=1` gira la cabeza de 170° a 190° y mide el salto de balance L/R entre bloques de 5 ms: 8.6 dB antes, 0.2 dB ahora.

Nivel de una fuente sola en cada oído (medido con `VOIDEQ_DSPTEST=1`):

| ángulo | graves L / R (200 Hz) | agudos L / R al 100 % | agudos L / R al 200 % |
|---|---|---|---|
| 0° (frente) | −3.0 / −3.0 dB | −3.0 / −3.0 dB | −3.0 / −3.0 dB |
| 90° (derecha) | −3.1 / −2.8 dB | −9.2 / +1.1 dB | −13.2 / +5.3 dB |
| 170° | −4.1 / −4.1 dB | −9.9 / −6.6 dB | −15.6 / −10.2 dB |
| 180° (atrás) | −4.1 / −4.1 dB | −8.0 / −8.0 dB | −12.7 / −12.7 dB |

![Agudos en cada oído según el ángulo: esfera al 100 %, al 200 % y HRTF medidas](docs/img/ears.svg)

Con **HRTF MEDIDAS** el oído del lado opuesto tiene muescas profundas que cambian con el ángulo (la oreja y la cabeza real), y de espaldas los agudos bajan en los dos oídos: es lo que la esfera no puede imitar.

El modelo anterior era un paneo de volumen ($\sin\theta'$ con ley *equal-power*): daba lo mismo de frente que de espaldas, al girar un poco de espaldas subía el volumen de un oído en todas las frecuencias, y a 90° el otro oído quedaba en silencio.

Las reflexiones de la sala no llevan filtro propio: la sombra se les aplica como ganancia media, $\sqrt{(1+\alpha^2)/2}$. Los agudos además reciben una pista de altura: $\times(1 + 0.18\sin\phi')$.

Las demoras fraccionarias se leen con interpolación lineal entre dos muestras del buffer circular.

**Sin "zipper noise".** La orientación de la cabeza se suaviza por buffer, $h_1 = h_0 + (h_\text{target}-h_0)\cdot\min(1, N/(0.06 f_s))$, y dentro del buffer las ganancias y demoras se interpolan linealmente de $h_0$ a $h_1$ muestra por muestra.

### 6. Acústica de sala sin raytracing

![Método de fuentes imagen](docs/img/image-source.svg)

El raytracing lanza miles de rayos y sigue sus rebotes, lo que es carísimo para hacerlo en tiempo real y en cada muestra. Pero si la sala es una **caja rectangular** ("shoebox"), las reflexiones tempranas se pueden calcular **exactamente** con el **método de fuentes imagen** (Allen & Berkley, 1979):

> Rebotar en una pared plana equivale a escuchar una copia de la fuente **espejada detrás de esa pared**. El camino real (fuente → pared → oído) mide exactamente lo mismo que la recta de la imagen al oído.

Así que en lugar de trazar rayos se hace **una cuenta por superficie**: 6 reflexiones de primer orden por parlante. Para las reflexiones tardías, que son estadísticas y no direccionales, se usa una red de retardos realimentada (FDN).

En el mapa 3D, el botón **REBOTES** muestra esto en vivo. Al tocar un parlante aparece su camino de rebote en el techo (blanco) y en el piso (rojo), calculado con la misma fuente imagen que usa el DSP. Unos frentes de onda en cámara lenta viajan por esos caminos y dejan una onda en la superficie al tocarla. La etiqueta muestra tres datos de cada rebote:

- **Demora:** cuántos milisegundos después del sonido directo llega.
- **Nivel:** cuántos dB por debajo del directo suena, calculado como $20\log_{10}(m\cdot g_\text{sup}\cdot d/d')$, igual que en el DSP.
- **Filtro:** hasta qué frecuencia conserva los agudos el material de la superficie.

![Rebotes en piso y techo](docs/img/map-bounces.png)

#### Geometría

El oyente está en el origen, con los oídos a 1.1 m del piso. La sala mide como mínimo 5 × 6 m y crece hasta que entran todos los parlantes, con 0.6 m de margen:

$$W = \max\big(2.5,\ \max_i|x_i|+0.6\big),\qquad L = \max\big(3,\ \max_i|z_i|+0.6\big),\qquad y_\text{piso} = -1.1,\qquad y_\text{techo} = H-1.1$$

#### Fuentes imagen

Para una fuente en $S = (x,y,z)$:

| Superficie | Imagen $S'$ |
|---|---|
| Piso | $(x,\ 2y_\text{piso}-y,\ z)$ |
| Techo | $(x,\ 2y_\text{techo}-y,\ z)$, con $y_\text{techo}+0.6$ si es bombé |
| Pared izquierda / derecha | $(\mp 2W - x,\ y,\ z)$ |
| Pared frontal / trasera | $(x,\ y,\ \mp 2L - z)$ |

Con $d = |S|$ y $d' = |S'|$, cada reflexión es un *tap* con:

$$\tau = \frac{d'-d}{343\ \text{m/s}} + \tau_\text{extra},\qquad g = m\cdot g_\text{sup}\cdot\frac{d}{d'},\qquad m = 10^{\text{mezcla}_\text{dB}/20}\cdot 2.6$$

- El factor $d/d'$ es la atenuación por distancia extra.
- El 2.6 calibra la mezcla para que "−14 dB" mida realmente unos −14 dB respecto del directo, porque las superficies ya absorben entre 3 y 8 dB.

**Absorción por material.** Cada tap pasa por un pasabajos de un polo, $y \leftarrow y + (1-a)(x-y)$ con $a = e^{-2\pi f_c/f_s}$:

| Superficie | $g_\text{sup}$ | $f_c$ |
|---|---|---|
| Piso duro | 0.70 | 11 kHz |
| Piso con alfombra | 0.42 | 1.4 kHz |
| Techo plano | 0.60 | 8 kHz |
| Techo bombé | 0.50 | 6 kHz |
| Paredes (vacío) | 0.62 | 9 kHz |
| Laterales y fondo (amueblado) | 0.62 × 0.63 (−4 dB) | 3.5 kHz |
| Frente (amueblado) | 0.62 × 0.89 | 6 kHz |

**Techo bombé.** Una bóveda real no devuelve un único rebote: lo desparrama. Por eso, además de subir el plano 0.6 m, se agregan dos micro-rebotes escalonados y abiertos en estéreo. Esto evita el "foco" que colorea el sonido.

| Extra | Ganancia | $f_c$ | $\tau_\text{extra}$ | Desvío de azimut |
|---|---|---|---|---|
| 1 | $0.6\,g_\text{techo}$ | 5 kHz | +2.3 ms | +0.44 rad |
| 2 | $0.4\,g_\text{techo}$ | 4 kHz | +4.7 ms | −0.44 rad |

**Los rebotes giran con la cabeza.** La dirección de llegada de cada tap es la de su imagen:

$$\theta = \mathrm{atan2}(x', -z'),\qquad \phi = \arcsin(y'/d')$$

Esa dirección pasa por la **misma rotación de cabeza y el mismo ILD/ITD** que el sonido directo. Al girar, el rebote de la pared izquierda se sigue escuchando desde la pared izquierda.

**Costo.** 8 fuentes × 8 taps = 64 lecturas fraccionarias más 64 filtros de un polo por muestra. Toda la geometría (espejos, raíces cuadradas, `atan2`) se calcula **una sola vez**, cuando cambia un parámetro, fuera del hilo de audio.

#### Cola difusa: FDN 4×4

Después de los primeros rebotes el campo es difuso, así que no hace falta saber de dónde viene cada reflexión. Se usan 4 líneas de retardo realimentadas a través de una **matriz de Householder**:

$$\mathbf{A} = \mathbf I - \tfrac12\mathbf 1\mathbf 1^\top \quad\Rightarrow\quad \text{fb}_i = \Big(o_i - \tfrac12\sum_j o_j\Big)\, g_i$$

Para $N = 4$ esa matriz es ortogonal: conserva la energía y mezcla todas las líneas con todas, lo que da una cola densa y sin resonancias.

- **Retardos** (primos entre sí): 29.7, 37.1, 41.1 y 43.7 ms, multiplicados por $\sqrt{\text{área}/30\,\text{m}^2}$.
- **Ganancia por línea** para el tiempo de reverberación $T_{60}$ buscado:

$$g_i = 10^{-3D_i/(T_{60}f_s)}$$

- **$T_{60}$ según la sala** (limitado a 0.18–1.0 s):

$$T_{60} = 0.42 + 0.09(H-2.7) + 0.12[\text{bombé}] - 0.08[\text{alfombra}] - 0.14[\text{amueblado}] + 0.1\big(\tfrac{\text{área}}{30}-1\big)$$

- **Amortiguación de agudos** dentro del lazo: pasabajos a 6 kHz (3.5 kHz si está amueblado; ×0.8 con alfombra).
- **Entrada y salida:** entra $\pm\tfrac12\sum x$ con signos alternados, sale $L = (o_0+o_2)\,t$ y $R = (o_1+o_3)\,t$, con $t = 0.35\,m$, decorrelacionado entre oídos.

### 7. Soft clip

$$y = \begin{cases} x & |x|\le 0.85\\ \mathrm{sgn}(x)\big[0.85 + 0.15\tanh\big(\tfrac{|x|-0.85}{0.15}\big)\big] & |x|>0.85\end{cases}$$

---

## Versión web

`docs/` es una versión para el navegador que se publica con GitHub Pages:

- **`dsp.js`**: el mismo motor que `DSP.swift`, portado a JavaScript (EQ, crossfeed, ancho, escena 3D, fuentes imagen con tamaño y rebote, FDN, normalización coherente, limitador y soft clip, más las opciones avanzadas). Las HRTF y la corrección XM5 se cargan de `docs/res/` (las mismas que usa la app). Corre dentro de un **AudioWorklet** (`worklet.js`), muestra por muestra y sin reservar memoria en el loop de audio.
- **Captura de pestaña**: `getDisplayMedia` con `suppressLocalAudioPlayback`. La pestaña original queda en silencio y se escucha la versión procesada. Hace falta Chrome o Edge de escritorio y dejar marcado "Compartir audio de la pestaña". Safari y Firefox no dejan capturar el audio de otras pestañas, pero se puede usar **ARCHIVO** para procesar un audio local.
- **`scenes.js`**: las mismas escenas que la app de Mac, con su sala y su decorado.
- **`map3d.js`**: el mapa 3D portado a Canvas 2D, con órbita, arrastre de parlantes y decorado.
- **Consumo**: el panel AVANZADO mide cada opción en el navegador con un motor aparte (1 s de audio, mejor de 3). En un M-series con Chrome: base ~4 % de un núcleo, HRTF +6.6 %, el resto ≤ 0.4 %.
- **Lo que no tiene**: head tracking y procesamiento de todo el sistema. Para eso está la app de Mac.

Para probarla localmente:

```bash
python3 -m http.server 8000 --directory docs
```

## Head tracking

- **AirPods / Beats:** `CMHeadphoneMotionManager` entrega la orientación de la cabeza (actitud) directamente.
- **Sony WH-1000XM5:** la app incluye, en `Contents/Helpers`, el ejecutable de **[Sony Head Tracker v2.2.0](https://github.com/NicholasSlattery/sony-head-tracker)** de Nicholas Slattery, sin modificar. Habla el protocolo HID de Android Head Tracker y manda yaw, pitch y roll en JSON por UDP a `127.0.0.1:14243` (~25 muestras por segundo). Si el Bluetooth queda trabado, el botón "Reconectar" cierra y reabre la conexión con `IOBluetooth`.

Convención: yaw positivo = giro a la izquierda, pitch positivo = mirar arriba (regla de la mano derecha). Botón **RECENTRAR** para fijar el frente.

### Calibración

![Calibración](docs/img/calibration.png)

Cada sensor mide distinto: el sentido de los ejes puede venir invertido y los grados no siempre son reales (los Sony, por ejemplo, se quedan cortos en los giros grandes). El botón **CALIBRAR** abre un asistente de cinco pasos:

1. **Frente:** quieto 1,5 s; ahí se fija el centro.
2. **Izquierda, derecha, arriba y abajo:** girás hasta el tope cómodo de un cuello (unos 90° para cada lado, 60° arriba y 50° abajo) y sostenés 1,2 s. Un paso cuenta cuando pasás de 25° de giro (o 18° de inclinación) y te quedás quieto dentro de ±3°.

Con los ángulos medidos $m$ se calcula el sentido de cada eje (el primer giro de cada eje define el signo) y un factor por lado:

$$k = \mathrm{clamp}\!\left(\frac{\theta_{\text{objetivo}}}{|m|},\ 0.4,\ 2.5\right) \qquad \theta_{\text{salida}} = k_{\text{lado}}\cdot s\cdot\theta_{\text{sensor}}$$

Así un giro real de 90° le llega al motor como 90° y los parlantes quedan quietos en la sala. Al terminar, **INTENSIDAD** pasa a 100 % y el resultado queda guardado en las preferencias.

## El mapa 3D

El mapa es un `Canvas` de SwiftUI, sin SceneKit ni Metal:

- **Proyección perspectiva:** $p = c + f\,\big(\tfrac{\vec r\cdot\hat x}{\vec r\cdot\hat z},\ -\tfrac{\vec r\cdot\hat y}{\vec r\cdot\hat z}\big)$, con una cámara orbital.
- **Dibujo:** cada objeto es una nube de puntos (gabinetes, cabeza en esfera de Fibonacci, sala) que se ordena por profundidad (*painter's algorithm*).
- **Corte arquitectónico:** las paredes del lado de la cámara no se dibujan, para ver la sala como una maqueta abierta.
- **Arrastre:** mover un parlante desproyecta el cursor sobre su plano horizontal (intersección rayo–plano).
- **Teclado:** las flechas mueven el parlante elegido 10 cm en planta (↑ = hacia el frente; con ⇧, 50 cm); ⌥↑/⌥↓ cambian la altura de a 5°. Esc deselecciona o cierra el editor.
- **Sin chasquidos:** mover un parlante no reinicia filtros ni demoras. Dirección, nivel, demora y dirección de cada reflexión se deslizan hacia el valor nuevo con una constante de ~50 ms por bloque de audio, y adentro del bloque se interpolan muestra a muestra. Como la sala crece para que entren los parlantes, al moverlos también cambia el largo de las 4 líneas de la cola FDN: esas demoras se leen con interpolación fraccional y se deslizan más lento (~300 ms), porque cambiarlas rápido dentro de la realimentación ensucia. `VOIDEQ_DSPTEST=1 .build/release/VoidEQ` lo mide: pasa un seno moviendo un parlante cada 20 ms (con la sala cambiando de tamaño) y compara el salto máximo entre muestras con el del parlante quieto: antes ×1600, ahora ×1,2 sin sala y ×2,2 con sala. La versión web usa el mismo esquema (×33 → ×1,6).

---

## Compilar

Requiere Xcode Command Line Tools (Swift 5.10+) y el binario universal de [Sony Head Tracker v2.2.0](https://github.com/NicholasSlattery/sony-head-tracker/releases) (bajalo de sus releases):

```bash
./build.sh            # instala /Applications/VOID EQ.app
./build.sh beta       # build/VOID EQ Beta.app, para probar sin tocar la instalada
```

La ruta del binario de Sony se puede cambiar con `SONY_HEAD_TRACKER_BIN=/ruta/al/binario ./build.sh`.

La primera vez, macOS pide permiso de **grabación de audio del sistema** (Ajustes → Privacidad). Como la firma es ad-hoc, después de recompilar puede volver a pedirlo.

### Regenerar las capturas del README

```bash
swift build -c release && VOIDEQ_SNAPSHOT="$PWD/docs/img" .build/release/VoidEQ
```

En modo captura la app no toca el audio, el head tracking ni las preferencias: renderiza las vistas con `ImageRenderer` y sale.

## Créditos

- **[Sony Head Tracker](https://github.com/NicholasSlattery/sony-head-tracker)**, de [Nicholas Slattery](https://github.com/NicholasSlattery) y sus contribuidores (MIT). Es el que lee los sensores de movimiento de los Sony WH-1000XM5. VOID EQ empaqueta su ejecutable de macOS sin cambios y solo escucha la orientación que manda por UDP local. La licencia completa está en [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt) y también va dentro de la app, en `Contents/Resources`.
  Si te sirve el head tracking con tus Sony, dale una ⭐ a [su repo](https://github.com/NicholasSlattery/sony-head-tracker).
- **[SADIE II](https://zenodo.org/records/12092466)** (AudioLab, University of York, Apache 2.0): las HRTF de HRTF MEDIDAS son las del sujeto D2, convertidas como explica [Resources/README-HRTF.md](Resources/README-HRTF.md).
- **[AutoEq](https://github.com/jaakkopasanen/AutoEq)** de Jaakko Pasanen (MIT), con la medición de oratory1990: el perfil de CORRECCIÓN SONY WH-1000XM5.

## Referencias

- J. B. Allen, D. A. Berkley — *Image method for efficiently simulating small-room acoustics*, JASA 1979.
- R. Bristow-Johnson — *Audio EQ Cookbook*.
- J.-M. Jot, A. Chaigne — *Digital delay networks for designing artificial reverberators*, AES 1991.
- Lord Rayleigh — *Duplex theory* (ITD/ILD), 1907.
- C. P. Brown, R. O. Duda — *A structural model for binaural sound synthesis*, IEEE Trans. Speech and Audio Processing, 1998.
- R. S. Woodworth — *Experimental Psychology*, 1938 (ITD de una cabeza esférica).
- C. Armstrong, L. Thresh, D. Murphy, G. Kearney — *A Perceptual Evaluation of Individual and Non-Individual HRTFs: A Case Study of the SADIE II Database*, Applied Sciences 8(11):2029, 2018.
- M. R. Schroeder — *Natural sounding artificial reverberation*, JAES 1962 (allpass de la cola binaural).
- D. S. Brungart, W. M. Rabinowitz — *Auditory localization of nearby sources: head-related transfer functions*, JASA 1999 (campo cercano).
