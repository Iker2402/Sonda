import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/spectrum.dart';

/// A song as a list of sections: (seconds, level 0-255, bass 0-255).
SpectrumData song(List<(double, int, int)> sections, {int fps = 25}) {
  const bands = 24;
  final rnd = Random(3);
  final frames = <int>[];
  for (final (secs, level, bass) in sections) {
    for (var i = 0; i < (secs * fps).round(); i++) {
      // A little beat so it is not perfectly flat.
      final beat = i % (fps ~/ 2) < 3 ? 1.0 : 0.85;
      for (var b = 0; b < bands; b++) {
        final v = b < 6 ? bass * beat : level * 0.7;
        frames.add((v + rnd.nextInt(10) - 5).round().clamp(0, 255));
      }
      frames.add((level * beat + rnd.nextInt(8) - 4).round().clamp(0, 255));
    }
  }
  return SpectrumData.fromFrames(
    fps: fps,
    bands: bands,
    frames: Uint8List.fromList(frames),
  );
}

void main() {
  test('finds the chorus after a quiet verse', () {
    final d = song([
      (12, 70, 40), // intro
      (40, 130, 120), // verse
      (8, 150, 60), // build-up without bass
      (30, 235, 230), // chorus: it explodes at 60 s
      (30, 140, 120),
      (25, 235, 230),
      (10, 60, 30),
    ]);
    final drop = d.findDrop()!;
    expect(drop.inMilliseconds, inInclusiveRange(59000, 61000));
  });

  test('a drop after a long build-up', () {
    final d = song([
      (20, 90, 80),
      (25, 160, 30), // build-up
      (40, 240, 250), // drop at 45 s
      (30, 120, 100),
    ]);
    expect(d.findDrop()!.inMilliseconds, inInclusiveRange(44000, 46000));
  });

  test('songs that are too short give no drop', () {
    expect(song([(15, 200, 200)]).findDrop(), isNull);
  });
}
