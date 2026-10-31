# Sonido 360°: diseño de los filtros

Estos scripts generan `assets/sound/space_44100.f32`, `space_48000.f32` y
`space.json`, los filtros del "Sonido 360°" (sonido envolvente para
auriculares). La app solo mezcla los cuatro componentes según la
intensidad (`SoundService.mixSpace`); el diseño se hace aquí, una vez.

- `design_space.py`: altavoces virtuales (delante, detrás, sala) con las
  HRTF de MIT KEMAR, graves gestionados aparte y normalización de volumen.
  Uso: `python3 design_space.py ../../assets/sound`
- `load_kemar.py`: lee las HRTF MIT KEMAR (oreja normal; Gardner y Martin,
  MIT Media Lab, 1994) del pickle que trae el paquete `slab` de PyPI, con
  un unpickler que solo admite arrays de numpy. Copia ese pickle aquí como
  `kemar_slab.pkl` (no se sube al repositorio).
- `analyze.py`: respuesta, ITD/ILD y volumen de una mezcla.
- `mkwav.py`: escribe una mezcla como WAV de 4 canales para probarla en mpv.

Necesita numpy y scipy. Si cambian los filtros, sube
`SpaceData.version` en `lib/services/sound_service.dart` para que el PC
vuelva a escribir sus copias en WAV.

El motor de Android (`packages/just_audio/.../SondaDsp.java`) se prueba con
`tool/dsp/DspCli.java` (`java DspCli selftest`).
