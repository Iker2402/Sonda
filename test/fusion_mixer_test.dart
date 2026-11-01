import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/fusion/fusion_mixer.dart';
import 'package:sonda/services/fusion/fusion_plan.dart';

StereoPcm stereo(
  double seconds,
  double Function(double t) f, {
  int rate = 44100,
}) {
  final n = (seconds * rate).round();
  final d = Int16List(n * 2);
  for (var i = 0; i < n; i++) {
    final v = (f(i / rate) * 32767).round().clamp(-32768, 32767);
    d[i * 2] = v;
    d[i * 2 + 1] = v;
  }
  return StereoPcm(d, rate);
}

Int16List mix(
  StereoPcm a,
  StereoPcm b,
  FusionPlan plan, {
  double from = 0,
  double? length,
}) {
  final chunks = <Int16List>[];
  mixFusion(
    a: a,
    b: b,
    plan: plan,
    sink: (c) => chunks.add(Int16List.fromList(c)),
    from: from,
    length: length,
  );
  final total = chunks.fold<int>(0, (s, c) => s + c.length);
  final out = Int16List(total);
  var o = 0;
  for (final c in chunks) {
    out.setRange(o, o + c.length, c);
    o += c.length;
  }
  return out;
}

FusionPlan plainPlan({
  double duration = 10,
  double speed = 1,
  int semitones = 0,
  double offset = 0,
  double gainA = 1,
  double gainB = 1,
}) => FusionPlan(
  durationSec: duration,
  bpm: 120,
  beatSec: 0.5,
  speedB: speed,
  semitonesB: semitones,
  offsetSec: offset,
  bStart: max(0, offset),
  bEnd: duration,
  fadeInSec: 0,
  fadeOutSec: 0,
  gainA: gainA,
  gainB: gainB,
);

/// Frequency of the left channel between [t0] and [t1] (zero crossings).
double frequency(Int16List x, double t0, double t1) {
  final a = (t0 * 44100).round(), b = (t1 * 44100).round();
  var crossings = 0;
  for (var i = a + 1; i < b; i++) {
    if (x[(i - 1) * 2] < 0 && x[i * 2] >= 0) crossings++;
  }
  return crossings / (t1 - t0);
}

void main() {
  final silence = stereo(12, (_) => 0);

  test('tempo and key at once: a 440 Hz tone two semitones up', () {
    final b = stereo(12, (t) => 0.5 * sin(2 * pi * 440 * t));
    final out = mix(silence, b, plainPlan(speed: 1.06, semitones: 2));
    expect(out.length ~/ 2, closeTo(10 * 44100, 300));
    final f = frequency(out, 2, 8);
    expect(f, closeTo(440 * pow(2, 2 / 12), 3));
  });

  test('clicks of the second song land where the plan says', () {
    // A click every 0.5 s of the second song's own time.
    final clicks = <double>[for (var t = 0.25; t < 12; t += 0.5) t];
    final b = stereo(12, (t) {
      for (final c in clicks) {
        final d = t - c;
        if (d >= 0 && d < 0.004) return 0.9 * sin(2 * pi * 2000 * d);
      }
      return 0;
    });
    final plan = plainPlan(speed: 1.05, offset: 0.4);
    final out = mix(silence, b, plan);
    final errs = <double>[];
    // Loudest point near each expected place.
    for (final c in clicks.where(
      (c) => plan.resultTimeOf(c) > 1 && plan.resultTimeOf(c) < 9,
    )) {
      final expected = plan.resultTimeOf(c);
      final lo = ((expected - 0.03) * 44100).round(),
          hi = ((expected + 0.03) * 44100).round();
      var best = lo, bestV = 0;
      for (var i = lo; i < hi; i++) {
        final v = out[i * 2].abs();
        if (v > bestV) {
          bestV = v;
          best = i;
        }
      }
      errs.add((best / 44100 - expected - 0.002) * 1000);
    }
    // Within 6 ms (the grains' nudge), and on average spot on.
    expect(errs.every((e) => e.abs() < 6.5), isTrue, reason: '$errs');
    expect(
      errs.reduce((a, b) => a + b) / errs.length,
      closeTo(0, 2.5),
      reason: '$errs',
    );
  });

  test('nothing is louder than -0.5 dBFS, whatever goes in', () {
    final a = stereo(12, (t) => 0.95 * sin(2 * pi * 60 * t));
    final b = stereo(12, (t) => 0.95 * sin(2 * pi * 700 * t));
    final out = mix(a, b, plainPlan(gainA: 1.4, gainB: 1.4));
    var peak = 0;
    for (final v in out) {
      peak = max(peak, v.abs());
    }
    expect(peak, lessThanOrEqualTo((0.944 * 32767).round() + 2));
    // And it is not crushed to nothing either.
    expect(peak, greaterThan(25000));
  });

  test('the base plays untouched where the second is silent', () {
    final a = stereo(12, (t) => 0.3 * sin(2 * pi * 330 * t));
    final b = stereo(2, (t) => 0.3 * sin(2 * pi * 500 * t));
    final plan = plainPlan(offset: 6).copyWithEnd(8);
    final out = mix(a, b, plan);
    // At 2 s: only the base, same level.
    final i = (2 * 44100);
    var peak = 0;
    for (var k = i; k < i + 2000; k++) {
      peak = max(peak, out[k * 2].abs());
    }
    expect(peak, closeTo(0.3 * 32767, 400));
    expect(frequency(out, 1, 3), closeTo(330, 2));
  });

  test('a preview is the same sound as the full mix at that point', () {
    final a = stereo(12, (t) => 0.3 * sin(2 * pi * 220 * t));
    final b = stereo(12, (t) => 0.3 * sin(2 * pi * 523 * t));
    final plan = plainPlan(speed: 1.03, offset: 1);
    final full = mix(a, b, plan);
    final part = mix(a, b, plan, from: 5, length: 2);
    expect(part.length ~/ 2, closeTo(2 * 44100, 300));
    // Same level and pitch (the grains may sit a few samples apart).
    expect(frequency(part, 0.5, 1.5), closeTo(frequency(full, 5.5, 6.5), 3));
  });

  test('WAV header', () {
    final h = wavHeader(44100);
    expect(String.fromCharCodes(h.sublist(0, 4)), 'RIFF');
    expect(ByteData.sublistView(h).getUint32(40, Endian.little), 44100 * 4);
  });

  test(
    'mixing to a file from a screen whose callbacks cannot travel',
    () async {
      final dir = await Directory.systemTemp.createTemp('fusion');
      addTearDown(() => dir.delete(recursive: true));
      final a = stereo(6, (t) => 0.3 * sin(2 * pi * 220 * t));
      final b = stereo(6, (t) => 0.3 * sin(2 * pi * 330 * t), rate: 48000);
      final pa = '${dir.path}/a.pcm', pb = '${dir.path}/b.wav';
      File(pa).writeAsBytesSync(a.data.buffer.asUint8List());
      File(pb).writeAsBytesSync([
        ...wavHeader(b.frames, rate: 48000),
        ...b.data.buffer.asUint8List(),
      ]);
      // Like a screen's callback: it holds something that cannot be sent to
      // another isolate.
      final unsendable = RawReceivePort();
      addTearDown(unsendable.close);
      final seen = <double>[];
      final out = '${dir.path}/out.wav';
      await mixFusionToWav(
        pcmA: pa,
        rateA: 44100,
        pcmB: pb,
        rateB: 0,
        plan: plainPlan(duration: 6, offset: 1),
        outPath: out,
        onProgress: (d) {
          unsendable.hashCode;
          seen.add(d);
        },
      );
      final wav = File(out).readAsBytesSync();
      expect(wav.length, 44 + 6 * fusionRate * 4);
      expect(seen.last, 1);
      final back = StereoPcm.read(out, 0);
      expect(back.rate, fusionRate);
      expect(back.frames, 6 * fusionRate);
    },
  );

  test('what leaked into the voice between phrases is turned down', () {
    // The "voice": a loud 300 Hz tone for one second of every two, and a
    // quiet hi-hat-like 6 kHz tone (40 dB down) all the time.
    final voice = stereo(8, (t) {
      final sings = (t % 2) < 1;
      return (sings ? 0.5 * sin(2 * pi * 300 * t) : 0) +
          0.005 * sin(2 * pi * 6000 * t);
    });
    final silence = stereo(8, (t) => 0);
    final plan = FusionPlan(
      durationSec: 8,
      bpm: 120,
      beatSec: 0.5,
      speedB: 1,
      semitonesB: 0,
      offsetSec: 0,
      bStart: 0,
      bEnd: 8,
      fadeInSec: 0,
      fadeOutSec: 0,
      gainA: 1,
      gainB: 1,
      gateDb: 20 * log(0.35) / ln10 - 26,
    );
    double rms(Int16List x, double t0, double t1) {
      var acc = 0.0;
      final a = (t0 * 44100).round(), b = (t1 * 44100).round();
      for (var i = a; i < b; i++) {
        acc += pow(x[i * 2] / 32768, 2);
      }
      return sqrt(acc / (b - a));
    }

    final gated = mix(silence, voice, plan);
    final open = mix(
      silence,
      voice,
      FusionPlan.fromJson({...plan.toJson(), 'gate': -200}),
    );
    // Singing: as it was.
    expect(rms(gated, 2.3, 2.8), closeTo(rms(open, 2.3, 2.8), 0.01));
    // Between phrases: the leak is far quieter (it was 0.0035 RMS).
    expect(rms(open, 3.4, 3.9), greaterThan(0.003));
    expect(rms(gated, 3.4, 3.9), lessThan(0.0006));
  });

  test('the music dips a little only while the voice sings', () {
    // Music: steady 2.5 kHz tone (right where the dip is). Voice: 300 Hz
    // from 2 s to 4 s.
    final music = stereo(6, (t) => 0.3 * sin(2 * pi * 2500 * t));
    final voice = stereo(
      6,
      (t) => t >= 2 && t < 4 ? 0.3 * sin(2 * pi * 300 * t) : 0,
    );
    final plan = plainPlan(duration: 6);
    final out = mix(music, voice, plan);
    final musicOnly = mix(music, stereo(6, (t) => 0), plan);
    double level(Int16List x, double t0, double t1) {
      var acc = 0.0;
      final a = (t0 * 44100).round(), b = (t1 * 44100).round();
      for (var i = a; i < b; i++) {
        acc += pow(x[i * 2] / 32768, 2);
      }
      return sqrt(acc / (b - a));
    }

    // Before the voice: untouched.
    expect(level(out, 0.5, 1.5), closeTo(level(musicOnly, 0.5, 1.5), 0.002));
    // While it sings: the 2.5 kHz tone is a few dB down (the voice adds
    // its own 300 Hz, so compare against the sum of both levels).
    final voiceLevel = 0.3 / sqrt2;
    final musicLevel = level(musicOnly, 2.5, 3.5);
    final both = level(out, 2.5, 3.5);
    final musicThen = sqrt(max(0, both * both - voiceLevel * voiceLevel));
    final dipDb = 20 * log(musicThen / musicLevel) / ln10;
    expect(dipDb, lessThan(-2.5));
    expect(dipDb, greaterThan(-4.5));
    // Well after: back to normal.
    expect(level(out, 5.2, 5.8), closeTo(level(musicOnly, 5.2, 5.8), 0.002));
  });
}

extension on FusionPlan {
  FusionPlan copyWithEnd(double end) => FusionPlan(
    durationSec: durationSec,
    bpm: bpm,
    beatSec: beatSec,
    speedB: speedB,
    semitonesB: semitonesB,
    offsetSec: offsetSec,
    bStart: bStart,
    bEnd: end,
    fadeInSec: fadeInSec,
    fadeOutSec: fadeOutSec,
    gainA: gainA,
    gainB: gainB,
  );
}
