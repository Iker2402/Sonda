import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sonda/services/fusion/fusion_cover.dart';
import 'package:sonda/services/fusion/fusion_match.dart';
import 'package:sonda/services/fusion/fusion_plan.dart';
import 'package:sonda/services/fusion/rhythm.dart';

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
}
