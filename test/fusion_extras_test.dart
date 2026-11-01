import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sonda/services/fusion/fusion_cover.dart';
import 'package:sonda/services/fusion/fusion_match.dart';
import 'package:sonda/services/fusion/fusion_plan.dart';
import 'package:sonda/services/fusion/rhythm.dart';
import 'package:sonda/services/fusion/stem_stats.dart';

Uint8List solid(int r, int g, int b, {int w = 300, int h = 300}) =>
    Uint8List.fromList(
      img.encodePng(
        img.Image(width: w, height: h)..clear(img.ColorRgb8(r, g, b)),
      ),
    );

void main() {
  test('fusion cover: the base on the left, the second on the right', () {
    final out = img.decodeJpg(
      fusionCoverBytes(solid(255, 0, 0), solid(0, 0, 255, w: 400, h: 240))!,
    )!;
    expect(out.width, 640);
    expect(out.height, 640);
    final left = out.getPixel(60, 320), right = out.getPixel(580, 320);
    expect(left.r, greaterThan(200));
    expect(left.b, lessThan(60));
    expect(right.b, greaterThan(200));
    expect(right.r, lessThan(60));
    // The line of light in the middle.
    final mid = out.getPixel(320, 320);
    expect(mid.r + mid.g + mid.b, greaterThan(600));
  });

  test('fusion cover with one or no covers', () {
    final one = img.decodeJpg(fusionCoverBytes(null, solid(0, 255, 0))!)!;
    expect(one.getPixel(10, 10).g, greaterThan(200));
    expect(fusionCoverBytes(null, null), isNull);
    expect(fusionCoverBytes(Uint8List.fromList([1, 2, 3]), null), isNull);
  });

  test('match in words', () {
    const a = RhythmInfo(
      bpm: 128,
      beatSec: 0.1,
      key: 21,
      keyStrength: 0.2,
      beatStrength: 0.6,
    );
    const b = RhythmInfo(
      bpm: 124,
      beatSec: 0.3,
      key: 2,
      keyStrength: 0.2,
      beatStrength: 0.6,
    );
    final plan = planFusion(
      a: a,
      b: b,
      durA: 200,
      durB: 180,
      dropA: 60,
      dropB: 50,
    );
    final m = describeMatch(a, b, plan);
    expect(m.tempo, '124 → 128 BPM (+3 %)');
    // D major moved to C major (relative of A minor).
    expect(m.key, 'Re mayor → Do mayor (−2 semitonos)');
    expect(m.level, 3);
    expect(m.notes, isEmpty);
    expect(shiftedKey(2, -2), 0);
    expect(shiftedKey(14, 3), 17);
  });

  test('the preview point is where both big moments meet', () {
    const a = RhythmInfo(bpm: 120, beatSec: 0, key: 0);
    const b = RhythmInfo(bpm: 120, beatSec: 0, key: 0);
    final plan = planFusion(
      a: a,
      b: b,
      durA: 200,
      durB: 200,
      dropA: 64,
      dropB: 40,
    );
    expect(plan.focusSec, closeTo(64, 0.01));
    expect(plan.offsetSec, closeTo(24, 0.01));
    final later = planFusion(
      a: a,
      b: b,
      durA: 200,
      durB: 200,
      dropA: 64,
      dropB: 40,
      shiftBars: 2,
    );
    expect(later.focusSec, closeTo(68, 0.01));
    expect(FusionPlan.fromJson(later.toJson()).focusSec, closeTo(68, 0.01));
  });

  /// A voice part that sings [phrase] seconds and rests [gap] seconds,
  /// over and over, for [seconds].
  StemStats singer(double seconds, {double phrase = 3.5, double gap = 0.5}) {
    final n = (seconds / stemStepSec).round();
    final levels = Float32List(n);
    for (var i = 0; i < n; i++) {
      final t = i * stemStepSec;
      levels[i] = (t % (phrase + gap)) < phrase ? 0.2 : 0.0005;
    }
    return StemStats(
      frames: (seconds * separationRate).round(),
      voiceLevel: levels,
      voiceDb: 20 * log(0.2) / ln10,
      musicDb: -16,
    );
  }

  test('the voice comes in and goes out between phrases', () {
    const a = RhythmInfo(bpm: 120, beatSec: 0, key: 0);
    const b = RhythmInfo(bpm: 120, beatSec: 0, key: 0);
    // Its chorus at 100 s lands on the music's at 60 s: it would come in
    // 40 s into its own song, which is in the middle of a phrase (phrases
    // of 3.5 s with 0.5 s rests: 40 s is the start of one).
    final voice = singer(240, phrase: 3.5, gap: 0.5);
    final plan = planFusion(
      a: a,
      b: b,
      durA: 180,
      durB: 240,
      dropA: 60,
      dropB: 101,
      voice: voice,
    );
    expect(plan.offsetSec, closeTo(-41, 0.01));
    // First rest at or after 41 s of the voice song: 43.5 s, so it comes
    // in at 2.5 s of the result, with a short fade.
    expect(plan.bStart, closeTo(2.5, 0.06));
    expect(plan.fadeInSec, lessThan(0.1));
    // It would go on after the music ends: it stops at a rest before
    // the last bar, not at the very end.
    expect(plan.bEnd, lessThan(180 - 2));
    expect(plan.bEnd, greaterThan(180 - 8));
    final tauEnd = plan.bSourceAt(plan.bEnd - 0.12);
    expect(voice.activityAt(tauEnd + 0.01), lessThan(0.1));
    expect(plan.fadeOutSec, lessThan(0.2));
  });

  test('levels: the voice 3 dB over the music, moved by the balance', () {
    const a = RhythmInfo(bpm: 120, beatSec: 0, key: 0);
    const b = RhythmInfo(bpm: 120, beatSec: 0, key: 0);
    final voice = singer(100);
    FusionPlan planWith(double balance) => planFusion(
      a: a,
      b: b,
      durA: 100,
      durB: 100,
      musicDb: -20,
      voice: voice,
      balance: balance,
    );
    double db(double g) => 20 * log(g) / ln10;
    final mid = planWith(0.5);
    // Music: -20 → -18 dBFS.
    expect(db(mid.gainA), closeTo(2, 0.01));
    // Voice: -14 → -15 dBFS (3 dB over the music).
    expect(db(mid.gainB), closeTo(-1, 0.05));
    expect(db(planWith(0.8).gainB) - db(mid.gainB), closeTo(6, 0.05));
    expect(db(planWith(0.2).gainB) - db(mid.gainB), closeTo(-6, 0.05));
    // The gate sits 26 dB under where it sings.
    expect(mid.gateDb, closeTo(db(0.2) - 26, 0.01));
  });

  test('an instrumental in the voice slot is noticed', () {
    const a = RhythmInfo(
      bpm: 120,
      beatSec: 0,
      key: 0,
      keyStrength: 0.2,
      beatStrength: 0.6,
    );
    const b = a;
    final quiet = StemStats(
      frames: 100 * separationRate,
      voiceLevel: Float32List(2000)..fillRange(0, 2000, 0.003),
      voiceDb: 20 * log(0.003) / ln10,
      musicDb: -16,
    );
    final plan = planFusion(a: a, b: b, durA: 100, durB: 100, voice: quiet);
    final m = describeMatch(a, b, plan, voice: quiet);
    expect(m.notes.any((n) => n.contains('instrumental')), isTrue);
    expect(describeMatch(a, b, plan, voice: singer(100)).notes, isEmpty);
  });
}
