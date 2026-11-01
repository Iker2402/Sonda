import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/fusion/rhythm.dart';

/// A small synthetic song: kick on every beat, hi-hat between beats, and
/// sustained chords (the notes of [chord], as MIDI numbers).
Float32List song({
  required double bpm,
  required double firstBeat,
  required List<int> chord,
  double seconds = 60,
  int sr = 11025,
  int seed = 1,
}) {
  final rnd = Random(seed);
  final n = (seconds * sr).round();
  final x = Float32List(n);
  final period = 60 / bpm;
  // Chords.
  for (final note in chord) {
    final f = 440 * pow(2, (note - 69) / 12);
    for (var i = 0; i < n; i++) {
      x[i] += 0.08 * sin(2 * pi * f * i / sr);
    }
  }
  // Kick: a falling sine burst on each beat; hats: noise half way.
  for (var t = firstBeat; t < seconds; t += period) {
    final s = (t * sr).round();
    for (var i = 0; i < (0.15 * sr).round() && s + i < n; i++) {
      final tt = i / sr;
      final f = 120 * exp(-tt * 20) + 45;
      x[s + i] += 0.8 * exp(-tt * 18) * sin(2 * pi * f * tt);
    }
    final h = ((t + period / 2) * sr).round();
    for (var i = 0; i < (0.03 * sr).round() && h + i < n; i++) {
      x[h + i] += 0.15 * exp(-i / sr * 120) * (rnd.nextDouble() * 2 - 1);
    }
  }
  return x;
}

double phaseError(RhythmInfo r, double firstBeat) {
  final d = (r.beatSec - firstBeat) % r.beatPeriod;
  return min(d, r.beatPeriod - d);
}

void main() {
  test('128 BPM in A minor', () {
    final r = analyzeRhythm(
      song(bpm: 128, firstBeat: 0.3, chord: [57, 60, 64]),
      11025,
    );
    expect(r.bpm, closeTo(128, 0.05));
    expect(phaseError(r, 0.3), lessThan(0.015));
    expect(r.keyName, 'La menor');
    expect(r.beatStrength, greaterThan(0.3));
  });

  test('95 BPM in F major, beat not at zero', () {
    final r = analyzeRhythm(
      song(bpm: 95, firstBeat: 0.47, chord: [53, 57, 60, 65], seed: 2),
      11025,
    );
    expect(r.bpm, closeTo(95, 0.05));
    expect(phaseError(r, 0.47), lessThan(0.015));
    expect(r.keyName, 'Fa mayor');
  });

  test('fast songs are not halved, slow ones not doubled', () {
    final fast = analyzeRhythm(
      song(bpm: 174, firstBeat: 0.1, chord: [62, 66, 69], seconds: 40),
      11025,
    );
    // 174 or 87 are both fine as a count (the fusion folds halves and
    // doubles); never 116, which would put beats between the kicks.
    expect(
      [174.0, 87.0].any((b) => (fast.bpm - b).abs() < 0.1),
      isTrue,
      reason: '${fast.bpm}',
    );
    final slow = analyzeRhythm(
      song(bpm: 72, firstBeat: 0.2, chord: [55, 59, 62], seconds: 50),
      11025,
    );
    // 72 or 144 are both fine as a count; the beats must line up.
    expect(
      [72.0, 144.0].any((b) => (slow.bpm - b).abs() < 0.1),
      isTrue,
      reason: '${slow.bpm}',
    );
  });

  test('the wheel of keys', () {
    // C major = 8B, A minor = 8A, G major = 9B, E minor = 9A.
    expect(camelot(0), (number: 8, major: true));
    expect(camelot(21), (number: 8, major: false));
    expect(camelot(7), (number: 9, major: true));
    expect(camelot(16), (number: 9, major: false));
    expect(keyDistance(0, 21), 0); // relatives
    expect(keyDistance(0, 7), 1); // a fifth
    expect(keyDistance(0, 6), 6); // C and F# majors: opposite
    // D major against C major: down two semitones is the same key, but
    // D -> G (up 5) is too far; one semitone down gives Db (3B), so -2.
    expect(bestShift(0, 2), -2);
    // Already compatible: no change.
    expect(bestShift(0, 21), 0);
    expect(bestShift(0, 7), 0);
  });

  test('saved and read back', () {
    const r = RhythmInfo(bpm: 123.456, beatSec: 0.21, key: 14);
    final back = RhythmInfo.fromJson(r.toJson())!;
    expect(back.bpm, r.bpm);
    expect(back.key, 14);
    expect(back.keyName, 'Re menor');
    expect(RhythmInfo.fromJson({'bpm': 0, 'beat': 0, 'key': 1}), isNull);
  });
}
