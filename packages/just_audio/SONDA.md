# just_audio 0.10.6, patched for Sonda

Only `android/src/main/java/com/ryanheise/just_audio/AudioPlayer.java` changes:

- No video or text renderers, and those track types are disabled. An mp4
  plays its sound only. Without this, ExoPlayer (media3 1.4) starts the
  phone's hardware video decoder with a placeholder GL surface even though
  nothing is shown. When the decoder is busy (background video, thumbnail
  grabbing) the whole song fails with "No se pudo reproducir".
- Decoder fallback is enabled: if the preferred audio decoder cannot start,
  ExoPlayer tries the next one.
- An audio effect (the system equalizer) that the phone refuses to create is
  skipped instead of making the load fail.
