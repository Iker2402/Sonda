// The native stretcher (Signalsmith Stretch in libsonda_dsp). Needs the
// library: SONDA_DSP_LIB=build/sonda_dsp/libsonda_dsp.so after
// `cmake -S native/sonda_dsp -B build/sonda_dsp && cmake --build build/sonda_dsp`.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/fusion/stretch.dart';

const _rate = 44100;

/// Where the clicks of [x] are (local peaks over 0.5).
List<int> _peaks(Float32List x) => [
  for (var i = 1; i < x.length - 1; i++)
    if (x[i] > 0.4 && x[i] >= x[i - 1] && x[i] > x[i + 1]) i,
];

/// Frequency of a sine by counting zero crossings in the middle.
double _freq(Float32List x) {
  var n = 0;
  final a = x.length ~/ 4, b = 3 * x.length ~/ 4;
  for (var i = a + 1; i < b; i++) {
    if (x[i - 1] < 0 && x[i] >= 0) n++;
  }
  return n / ((b - a) / _rate);
}

void main() {
  final skip =
      Platform.environment['SONDA_DSP_LIB'] == null && !stretchAvailable()
      ? 'SONDA_DSP_LIB no definido'
      : null;
  test('stretches keeping the beats on the grid', () {
    // A click every half second for 4 s, played 25 % faster.
    final x = Float32List(_rate * 4);
    for (var k = 0; k < x.length; k += _rate ~/ 2) {
      for (var i = 0; i < 200; i++) {
        x[k + i] = sin(pi * i / 200);
      }
    }
    final out = (x.length / 1.25).round();
    final y = stretchChannels([x, x], out)[0];
    expect(y.length, out);
    final p = _peaks(y).where((i) => i > 1000 && i < out - 5000).toList();
    // Each click lands within 3 ms of where it should.
    for (final i in p) {
      final expected = ((i / (_rate * 0.4)).round()) * _rate * 0.4;
      expect(
        (i - expected).abs(),
        lessThan(0.003 * _rate),
        reason: 'clic en $i',
      );
    }
    expect(p.length, greaterThanOrEqualTo(5));
  }, skip: skip);

  test('transposes by semitones, with or without formants', () {
    final x = Float32List(_rate * 2);
    for (var i = 0; i < x.length; i++) {
      x[i] = 0.5 * sin(2 * pi * 220 * i / _rate);
    }
    for (final formants in [false, true]) {
      final y = stretchChannels(
        [x],
        x.length,
        semitones: 3,
        formants: formants,
      )[0];
      final f = _freq(y);
      expect(
        f,
        closeTo(220 * pow(2, 3 / 12), 4),
        reason: 'formantes $formants',
      );
    }
  }, skip: skip);
}
