// Taking the drums out of a song's music.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/services/fusion/drums.dart';

import 'separation_test.dart' show readRaw;

void main() {
  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('sonda batería');
  });
  tearDownAll(() async {
    await dir.delete(recursive: true);
  });

  test('a held chord stays out and the hits go in', () {
    const rate = 44100;
    const seconds = 8;
    final pcm = Int16List(rate * seconds * 2);
    final pad = Float64List(rate * seconds), hits = Float64List(rate * seconds);
    final rnd = Random(1);
    for (var i = 0; i < pad.length; i++) {
      final t = i / rate;
      pad[i] =
          0.15 *
          (sin(2 * pi * 220 * t) +
              sin(2 * pi * 277.2 * t) +
              sin(2 * pi * 329.6 * t));
      final b = t % 0.5;
      hits[i] = b < 0.05 ? (rnd.nextDouble() - 0.5) * 0.8 * exp(-b * 60) : 0;
    }
    for (var i = 0; i < pad.length; i++) {
      final v = ((pad[i] + hits[i]) * 32767).round().clamp(-32768, 32767);
      pcm[i * 2] = v;
      pcm[i * 2 + 1] = v;
    }
    final music = p.join(dir.path, 'musica.raw');
    final drums = p.join(dir.path, 'bateria.raw');
    File(music).writeAsBytesSync(pcm.buffer.asUint8List());
    final progress = <double>[];
    expect(
      splitDrumsNow(
        musicPath: music,
        drumsPath: drums,
        onProgress: progress.add,
      ),
      isTrue,
    );
    expect(progress.last, 1);
    final d = readRaw(drums);
    expect(d.length, pcm.length);
    // Correlation of the drums with the hits and with the chord.
    double corr(Float64List ref) {
      var xy = 0.0, xx = 0.0, yy = 0.0;
      for (var i = rate; i < ref.length - rate; i++) {
        final x = d[i * 2] / 32768;
        xy += x * ref[i];
        xx += x * x;
        yy += ref[i] * ref[i];
      }
      return xy / sqrt(xx * yy + 1e-12);
    }

    final cHits = corr(hits), cPad = corr(pad);
    // ignore: avoid_print
    print('correlación con los golpes $cHits, con el acorde $cPad');
    expect(cHits, greaterThan(0.8));
    expect(cPad.abs(), lessThan(0.2));
  });

  final real = Platform.environment['SONDA_DRUMS_MUSIC'];
  test(
    'a real song',
    () {
      final drums = p.join(dir.path, 'real_bateria.raw');
      final sw = Stopwatch()..start();
      expect(splitDrumsNow(musicPath: real!, drumsPath: drums), isTrue);
      // ignore: avoid_print
      print('${sw.elapsedMilliseconds} ms');
      final out = Platform.environment['SONDA_DRUMS_OUT'];
      if (out != null) File(drums).copySync(out);
    },
    skip: real == null ? 'SONDA_DRUMS_MUSIC no definido' : null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
