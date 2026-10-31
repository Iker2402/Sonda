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

## Sonda's sound chain (v1.6.0)

- `SondaDsp.java` (pure Java, no Android classes): equalizer (the same RBJ
  peaking filters as ffmpeg's `equalizer`), Realce (rebuilds the treble an
  encoder cut off, working from the song's measured cut-off), Sonido 360°
  (a 2x2 matrix of 4096-tap FIR filters, run as a partitioned FFT
  convolution) and a look-ahead limiter. Bit-exact pass-through when
  everything is off.
- `SondaAudioProcessor.java`: wraps it as a media3 `AudioProcessor`
  (16-bit, mono or stereo).
- `AudioPlayer.java`: the renderers factory builds the audio sink with that
  processor and without float output.
- `JustAudioPlugin.java`: the `sonda/dsp` channel (`update`) passes the
  settings from `lib/services/sound_service.dart` to every player.

The PC runs the same chain as an ffmpeg filter graph in libmpv
(`SoundService.buildGraph`). `tool/dsp/DspCli.java` runs the Java engine on
raw PCM files for testing.
