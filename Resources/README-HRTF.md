# Datos incluidos

- `hrtf-sadie-d2.bin` — HRIR del sujeto D2 de la base **SADIE II** (University of York, Apache 2.0),
  versión 48 kHz / 256 coeficientes. Convertidas con ecualización de campo difuso (fase mínima,
  ±12 dB, sin corregir debajo de 150 Hz ni arriba de 16 kHz), recortadas a 160 coeficientes y
  llevadas a una grilla de azimut cada 5° (+ = derecha) × elevación −90…90 cada 10°, en Float16.
  Formato: `"VQHR"`, versión, taps, nAz, nEl (u32), azStep, elMin, elStep (f32), datos
  `[el][az][oído L,R][coef]`.
- `autoeq-sony-wh-1000xm5.txt` — perfil ParametricEQ de **AutoEq** (MIT) para el Sony WH-1000XM5,
  medición de oratory1990.

Licencias completas en `THIRD_PARTY_NOTICES.txt`.
