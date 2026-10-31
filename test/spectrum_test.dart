import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/spectrum.dart';

void main() {
  test(
    'a 440 Hz tone lights the right band and round-trips through encode',
    () {
      const sr = 22050;
      final samples = Int16List(sr * 2); // 2 seconds
      for (var i = 0; i < samples.length; i++) {
        samples[i] = (sin(2 * pi * 440 * i / sr) * 20000).round();
      }
      final spec = analyzePcm(samples, sampleRate: sr, fps: 25, bands: 24);
      expect(spec.frameCount, 50);
      final out = Float32List(24);
      spec.bandsAt(const Duration(seconds: 1), out);
      // Band edges are log-spaced 40 Hz..11025 Hz: 440 Hz falls in band ~10.
      var best = 0;
      for (var b = 1; b < 24; b++) {
        if (out[b] > out[best]) best = b;
      }
      expect(best, inInclusiveRange(9, 11));
      expect(out[best], greaterThan(0.9));
      expect(out[23], lessThan(0.3));
      expect(spec.levelAt(const Duration(seconds: 1)), greaterThan(0.9));

      final again = SpectrumData.decode(spec.encode())!;
      expect(again.frameCount, spec.frameCount);
      final out2 = Float32List(24);
      again.bandsAt(const Duration(seconds: 1), out2);
      expect(out2, out);
      // Outside the song: silence.
      again.bandsAt(const Duration(seconds: 10), out2);
      expect(out2.every((v) => v == 0), isTrue);
    },
  );
}
