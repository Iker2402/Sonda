// Demucs (4 parts) through onnxruntime. Needs the model and the native
// library: SONDA_DEMUCS_MODEL (htdemucs.onnx with the spectrogram outside),
// SONDA_SHERPA_LIB (Linux: the sherpa-onnx C API next to libonnxruntime).
// SONDA_DEMUCS_SONG: 16-bit stereo raw at 44.1 kHz; SONDA_DEMUCS_OUT: where
// to leave the parts (to compare with the Python reference).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/fusion/demucs.dart';
import 'package:sonda/services/fusion/fusion_engine.dart';

void main() {
  final model = Platform.environment['SONDA_DEMUCS_MODEL'];
  final song = Platform.environment['SONDA_DEMUCS_SONG'];
  test(
    'splits a song into drums, bass, other and vocals',
    () {
      final out =
          Platform.environment['SONDA_DEMUCS_OUT'] ??
          Directory.systemTemp.createTempSync('sonda demucs').path;
      final pcm = StereoPcm.read(song!, demucsRate);
      final sw = Stopwatch()..start();
      final ok = separateDemucsNow(
        modelPath: model!,
        pcm: pcm,
        outDir: out,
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
      expect(ok, isTrue);
      for (final f in demucsFiles.values) {
        expect(File('$out/$f').lengthSync(), pcm.frames * 4);
      }
    },
    skip: model == null || song == null
        ? 'SONDA_DEMUCS_MODEL / SONDA_DEMUCS_SONG no definidos'
        : null,
    timeout: const Timeout(Duration(minutes: 20)),
  );
}
