import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:sonda/services/spectrum.dart';
import 'package:sonda/ui/widgets/music_aura.dart';

/// [seconds] of frames where band b has level [shape](b) (0..1).
SpectrumData song(double Function(int band) shape, {int seconds = 30}) {
  const fps = 25, bands = 24;
  final frames = Uint8List(fps * seconds * (bands + 1));
  for (var f = 0; f < fps * seconds; f++) {
    final o = f * (bands + 1);
    for (var b = 0; b < bands; b++) {
      frames[o + b] = (shape(b) * 255).round();
    }
    frames[o + bands] = 200;
  }
  return SpectrumData.fromFrames(fps: fps, bands: bands, frames: frames);
}

double hueDistance(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

void main() {
  final bassy = song((b) => b < 7 ? 0.95 : (b < 16 ? 0.5 : 0.15));
  final bright = song((b) => b < 7 ? 0.2 : (b < 16 ? 0.6 : 0.85));

  test('the profile tells bass-heavy from bright songs', () {
    expect(bassy.profile.low, greaterThan(0.9));
    expect(bassy.profile.high, lessThan(0.2));
    expect(bright.profile.high, greaterThan(bright.profile.low));
    expect(bassy.profile.level, closeTo(200 / 255, 0.01));
  });

  test('loud bass music leans warm, calm bright music leans cool', () {
    const green = Color(0xFF2E9E5B);
    final party = AuraMood()
      ..target = green
      ..setProfile(bassy.profile, -7.5)
      ..settle();
    final calm = AuraMood()
      ..target = green
      ..setProfile(bright.profile, -20)
      ..settle();
    expect(party.warmth, greaterThan(0.5));
    expect(calm.warmth, lessThan(-0.3));
    expect(party.drive, greaterThan(calm.drive + 0.4));

    final p = auraPaletteFor(party), c = auraPaletteFor(calm);
    double hue(Color x) => Hct.fromInt(x.toARGB32()).hue;
    // The warm light of the party song is nearer to red-magenta, the cool
    // light of the calm one nearer to cyan.
    expect(
      hueDistance(hue(p.warm), 350),
      lessThan(hueDistance(hue(c.warm), 350)),
    );
    expect(
      hueDistance(hue(c.cool), 195),
      lessThan(hueDistance(hue(p.cool), 195)),
    );
    // The song's own colour stays in the middle light.
    expect(
      hueDistance(hue(p.main), Hct.fromInt(green.toARGB32()).hue),
      lessThan(8),
    );
    // More energy, more colour.
    expect(
      Hct.fromInt(p.main.toARGB32()).chroma,
      greaterThan(Hct.fromInt(c.main.toARGB32()).chroma),
    );
  });

  test('the lights jump on a hit and settle when paused', () {
    final mood = AuraMood()
      ..color = const Color(0xFF7C4DFF)
      ..target = const Color(0xFF7C4DFF)
      ..setProfile(bassy.profile, -10);
    final quiet = Float32List(24);
    final hit = Float32List(24)..fillRange(0, 7, 1.0);
    for (var i = 0; i < 30; i++) {
      mood.step(1 / 30, quiet, 0.2, playing: true);
    }
    final before = mood.low;
    mood.step(1 / 30, hit, 0.9, playing: true);
    mood.step(1 / 30, hit, 0.9, playing: true);
    expect(mood.low, greaterThan(before + 0.3));

    // Paused: it eases to the resting picture and then stops asking for
    // frames.
    var frames = 0;
    while (mood.step(1 / 15, quiet, 0, playing: false)) {
      frames++;
      expect(frames, lessThan(15 * 30), reason: 'never settles');
    }
    expect(mood.low, closeTo(bassy.profile.low * 0.6, 0.02));
  });

  test('the colour moves smoothly to the next song', () {
    final mood = AuraMood()
      ..color = const Color(0xFFFF0000)
      ..target = const Color(0xFF0000FF);
    final quiet = Float32List(24);
    mood.step(1 / 30, quiet, 0, playing: true);
    expect(mood.color, isNot(const Color(0xFF0000FF)));
    for (var i = 0; i < 30 * 6; i++) {
      mood.step(1 / 30, quiet, 0, playing: true);
    }
    expect(mood.color, const Color(0xFF0000FF));
  });
}
