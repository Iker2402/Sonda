// Demucs (4 parts) through onnxruntime. Needs the model and the native
// library: SONDA_DEMUCS_MODEL (htdemucs.onnx with the spectrogram outside),
// SONDA_SHERPA_LIB (Linux: the sherpa-onnx C API next to libonnxruntime).
// SONDA_DEMUCS_SONG: 16-bit stereo raw at 44.1 kHz; SONDA_DEMUCS_OUT: where
// to leave the parts (voz.raw, musica.raw and bateria.raw).
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/fusion/demucs.dart';
import 'package:sonda/services/fusion/fusion_engine.dart';

void main() {
  final model = Platform.environment['SONDA_DEMUCS_MODEL'];
  final song = Platform.environment['SONDA_DEMUCS_SONG'];
  test('resamples 48 kHz to 44.1 kHz keeping a tone', () {
    final n = 48000;
    final data = Int16List(2 * n);
    for (var i = 0; i < n; i++) {
      final v = (sin(2 * pi * 1000 * i / 48000) * 16000).round();
      data[2 * i] = v;
      data[2 * i + 1] = v;
    }
    final out = resampleStereo(StereoPcm(data, 48000), 44100);
    expect(out.rate, 44100);
    expect(out.frames, 44100);
    // Still 1 kHz: zero crossings per second.
    var z = 0;
    for (var i = 1; i < out.frames; i++) {
      if ((out.data[2 * i] >= 0) != (out.data[2 * i - 2] >= 0)) z++;
    }
    expect(z, inInclusiveRange(1990, 2010));
  });

  test(
    'splits a song into voice, music and drums',
    () {
      final out =
          Platform.environment['SONDA_DEMUCS_OUT'] ??
          Directory.systemTemp.createTempSync('sonda demucs').path;
      final pcm = StereoPcm.read(song!, demucsRate);
      final sw = Stopwatch()..start();
      final stats = separateDemucsNow(
        modelPath: model!,
        pcm: pcm,
        voicePath: '$out/voz.raw',
        musicPath: '$out/musica.raw',
        drumsPath: '$out/bateria.raw',
        threads: 4,
      );
      // ignore: avoid_print
      print(
        '${pcm.seconds.toStringAsFixed(1)} s separated in ${sw.elapsed.inMilliseconds / 1000} s',
      );
      if (Platform.isLinux) {
        final hwm = File('/proc/self/status')
            .readAsLinesSync()
            .firstWhere((l) => l.startsWith('VmHWM'));
        // ignore: avoid_print
        print('memoria máxima: $hwm');
      }
      expect(stats, isNotNull);
      expect(stats!.frames, pcm.frames);
      // ignore: avoid_print
      print(
        'voz ${stats.voiceDb.toStringAsFixed(1)} dB, música ${stats.musicDb.toStringAsFixed(1)} dB',
      );
      for (final f in ['voz.raw', 'musica.raw', 'bateria.raw']) {
        expect(File('$out/$f').lengthSync(), pcm.frames * 4);
      }
    },
    skip: model == null || song == null
        ? 'SONDA_DEMUCS_MODEL / SONDA_DEMUCS_SONG no definidos'
        : null,
    timeout: const Timeout(Duration(minutes: 20)),
  );
}
