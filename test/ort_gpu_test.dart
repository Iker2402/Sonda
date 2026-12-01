// Runs a small model with the onnxruntime Demucs uses: on the processor
// (SONDA_SHERPA_LIB, the onnxruntime next to sherpa-onnx) and on the
// graphics card (SONDA_ORT_DML, Windows: onnxruntime_dml.dll with
// DirectML.dll next to it). Both must give the right numbers; without a
// usable card the second must fail with a plain error (the app then uses
// the processor). Skipped when neither is given.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/fusion/ort.dart';

void main() {
  const model = 'test/fixtures/tiny_conv.onnx';
  final cpu = Platform.environment['SONDA_SHERPA_LIB']?.isNotEmpty == true;
  final gpu = Platform.environment['SONDA_ORT_DML']?.isNotEmpty == true;

  // y = relu(conv3x3(x)) + x, with every weight 1/36 and x all ones: 2 in
  // the middle, less on the edges, where the padding adds zeros.
  final x = Float32List(4 * 8 * 8)..fillRange(0, 4 * 8 * 8, 1);
  double expected(int i) {
    final r = (i % 64) ~/ 8, c = i % 8;
    final rows = (r == 0 || r == 7) ? 2 : 3;
    final cols = (c == 0 || c == 7) ? 2 : 3;
    return 1 + rows * cols * 4 / 36;
  }

  Float32List runOn({required bool card}) {
    final m = OrtModel.load(model, threads: 1, gpu: card);
    try {
      return m
          .run(
            [
              (x, const [1, 4, 8, 8]),
            ],
            [x.length],
          )
          .single;
    } finally {
      m.close();
    }
  }

  void check(Float32List y) {
    for (var i = 0; i < y.length; i++) {
      expect(y[i], closeTo(expected(i), 1e-4), reason: 'valor $i');
    }
  }

  test(
    'processor',
    () => check(runOn(card: false)),
    skip: cpu ? false : 'SONDA_SHERPA_LIB no definido',
  );

  test('graphics card (DirectML), or a plain error to fall back on', () {
    // The library and DirectML.dll must load (a missing file or runtime is
    // a packaging mistake).
    expect(Ort.gpuLibPath, isNotNull);
    Ort.openGpu();
    final Float32List y;
    try {
      y = runOn(card: true);
    } on Object catch (e) {
      // No usable card (GitHub's servers have none): a plain error and not
      // a crash, so Demucs goes on with the processor.
      printOnFailure('$e');
      // ignore: avoid_print
      print('Sin tarjeta gráfica utilizable aquí: $e');
      return;
    }
    check(y);
  }, skip: gpu ? false : 'SONDA_ORT_DML no definido');
}
