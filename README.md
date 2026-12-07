# VOID EQ

EQ y audio espacial para auriculares en macOS (14.4+), con estética Nothing.

- Captura el audio del sistema con Core Audio process taps y lo procesa en tiempo real.
- EQ paramétrico, crossfeed, ancho estéreo y escena 3D de parlantes virtuales (2.1, estudio, 5.1, 7.1, club, escenario).
- Acústica de sala: alto de techo, techo plano/bombé, piso duro/alfombra, vacío/amueblado.
- Head tracking con AirPods (CMHeadphoneMotionManager) o Sony WH-1000XM5 (vía el helper Sony Head Tracker).

## Compilar

```bash
./build.sh            # beta → build/VOID EQ Beta.app
./build.sh release    # instala /Applications/VOID EQ.app
```

Requiere el binario universal de Sony Head Tracker v2.2.0 (ruta por defecto en `build.sh`, o definí `SONY_HEAD_TRACKER_BIN`).
