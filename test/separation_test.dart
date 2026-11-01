// Splitting songs into voice and music with sherpa-onnx. Skipped unless
// SONDA_SEPARATION_MODEL points at a model: a Spleeter folder (vocals and
// accompaniment .onnx) or a UVR .onnx file. The library comes from
// SONDA_SHERPA_LIB, or next to the program. CI runs it on Windows against
// the DLLs that go into the exe.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/services/fusion/fusion_engine.dart';
import 'package:sonda/services/fusion/separation.dart';

SeparatorFiles? modelFrom(String? path) {
  if (path == null || path.isEmpty) return null;
  if (FileSystemEntity.isDirectorySync(path)) {
    String find(String start) => Directory(path)
        .listSync()
        .map((e) => e.path)
        .firstWhere(
          (f) => p.basename(f).startsWith(start) && f.endsWith('.onnx'),
        );
    return SeparatorFiles.spleeter(
      vocals: find('vocals'),
      music: find('accompaniment'),
    );
  }
  return SeparatorFiles.uvr(path);
}

/// About [seconds] of something like a song: a kick and hi-hat, a bass, a
/// pad, and a "voice" (a vowel-like harmonic tone with vibrato) that sings
/// two seconds of every three.
Int16List fakeSong(double seconds, int rate) {
  final n = (seconds * rate).round();
  final out = Int16List(n * 2);
  final rnd = Random(5);
  var phase = 0.0;
  for (var i = 0; i < n; i++) {
    final t = i / rate;
    final beat = t % 0.5;
    final kick = beat < 0.12
        ? sin(2 * pi * (60 - beat * 200) * beat) * exp(-beat * 30)
        : 0.0;
    final hat = (t % 0.25) < 0.02 ? (rnd.nextDouble() - 0.5) * 0.3 : 0.0;
    final bass = 0.25 * sin(2 * pi * 55 * t);
    final pad = 0.08 * (sin(2 * pi * 220 * t) + sin(2 * pi * 277.2 * t));
    final sings = (t % 3) < 2;
    final f0 = 196 * (1 + 0.01 * sin(2 * pi * 5.5 * t));
    phase += 2 * pi * f0 / rate;
    var voice = 0.0;
    if (sings) {
      for (var h = 1; h <= 12; h++) {
        // Formants around 700 and 1200 Hz.
        final f = f0 * h;
        final amp =
            exp(-pow((f - 700) / 300, 2)) +
            0.7 * exp(-pow((f - 1200) / 400, 2)) +
            0.05;
        voice += amp * sin(phase * h) / h;
      }
    }
    final l = 0.5 * kick + hat + bass + pad + 0.35 * voice;
    final r = 0.5 * kick + 0.8 * hat + bass + pad * 0.9 + 0.35 * voice;
    out[i * 2] = (l.clamp(-1.0, 1.0) * 26000).round();
    out[i * 2 + 1] = (r.clamp(-1.0, 1.0) * 26000).round();
  }
  return out;
}

Int16List readRaw(String path) {
  final b = File(path).readAsBytesSync();
  return Int16List.view(b.buffer, b.offsetInBytes, b.lengthInBytes ~/ 2);
}

void main() {
  final model = modelFrom(Platform.environment['SONDA_SEPARATION_MODEL']);
  final song = Platform.environment['SONDA_SEPARATION_SONG'];
  final skip = model == null ? 'SONDA_SEPARATION_MODEL no definido' : null;
  late Directory dir;

  setUpAll(() async {
    if (skip != null) return;
    dir = await Directory.systemTemp.createTemp('sonda separa ñ');
  });

  tearDownAll(() async {
    if (skip != null) return;
    await dir.delete(recursive: true).catchError((_) => dir);
  });

  test('the library is there', () {
    expect(separationAvailable(), isTrue);
  }, skip: skip);

  for (final rate in [44100, 48000]) {
    test(
      'splits a song in chunks that meet seamlessly ($rate Hz)',
      () async {
        final pcm = StereoPcm(fakeSong(70.4, rate), rate);
        final pcmPath = p.join(dir.path, 'cancion_$rate.pcm');
        File(pcmPath).writeAsBytesSync(pcm.data.buffer.asUint8List());
        final voice = p.join(dir.path, 'voz_$rate.raw');
        final music = p.join(dir.path, 'musica_$rate.raw');
        final progress = <double>[];
        final sw = Stopwatch()..start();
        final stats = await separateSong(
          pcmPath: pcmPath,
          rate: rate,
          model: model!,
          voicePath: voice,
          musicPath: music,
          onProgress: progress.add,
        );
        // ignore: avoid_print
        print(
          '$rate Hz: ${sw.elapsedMilliseconds} ms, voz ${stats!.voiceDb.toStringAsFixed(1)} dB, '
          'música ${stats.musicDb.toStringAsFixed(1)} dB',
        );
        final expected = (pcm.frames * separationRate / rate).round();
        expect(stats.frames, expected);
        final v = readRaw(voice), m = readRaw(music);
        expect(v.length, expected * 2);
        expect(m.length, expected * 2);
        expect(progress.last, 1.0);
        final chunk = separationChunk(model);
        expect(progress.length, (71 / chunk.core).ceil());

        // Voice + music is the song again (Spleeter's masks are not exact).
        var err = 0.0, sig = 0.0;
        final src = StereoPcm(pcm.data, rate);
        for (var f = 0; f < expected; f += 7) {
          final pos = f * rate / separationRate;
          final i = pos.round().clamp(0, src.frames - 1);
          for (var c = 0; c < 2; c++) {
            final x = src.data[i * 2 + c] / 32768;
            final y = (v[f * 2 + c] + m[f * 2 + c]) / 32768;
            if (rate == separationRate) err += (x - y) * (x - y);
            sig += x * x;
          }
        }
        if (rate == separationRate) {
          final snr = 10 * log(sig / max(err, 1e-12)) / ln10;
          // ignore: avoid_print
          print('voz + música vs original: ${snr.toStringAsFixed(1)} dB');
          expect(snr, greaterThan(10));
        }

        // No clicks where chunks meet: the jump from one sample to the next
        // around the first two seams is no bigger than anywhere else.
        double maxJump(Int16List d, int from, int to) {
          var j = 0;
          for (var f = max(1, from); f < min(to, d.length ~/ 2); f++) {
            j = max(j, (d[f * 2] - d[f * 2 - 2]).abs());
          }
          return j / 32768;
        }

        for (final d in [v, m]) {
          final overall = maxJump(d, 0, expected);
          for (final seam in [chunk.core, 2 * chunk.core]) {
            final at = seam * separationRate;
            expect(
              maxJump(d, at - 2000, at + 2000),
              lessThanOrEqualTo(overall),
            );
          }
        }

        // The voice sings two seconds of every three: its level follows.
        expect(stats.voiceLevel.length, closeTo(70.4 / stemStepSec, 2));
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 10)),
    );
  }

  test(
    'stops when asked',
    () async {
      final rate = 44100;
      final pcm = fakeSong(95, rate);
      final pcmPath = p.join(dir.path, 'larga.pcm');
      File(pcmPath).writeAsBytesSync(pcm.buffer.asUint8List());
      final mark = p.join(dir.path, 'parar');
      final voice = p.join(dir.path, 'voz_parada.raw');
      final music = p.join(dir.path, 'musica_parada.raw');
      final stats = await separateSong(
        pcmPath: pcmPath,
        rate: rate,
        model: model!,
        voicePath: voice,
        musicPath: music,
        cancelMark: mark,
        onProgress: (d) {
          if (d > 0.2) File(mark).writeAsStringSync('');
        },
      );
      expect(stats, isNull);
      expect(File(voice).existsSync(), isFalse);
      expect(File(music).existsSync(), isFalse);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 10)),
  );

  test(
    'a real song, if given',
    () async {
      final pcmPath = p.join(dir.path, 'real.wav');
      // Any 16-bit stereo WAV.
      File(song!).copySync(pcmPath);
      final pcm = StereoPcm.read(pcmPath, 44100);
      final stats = await separateSong(
        pcmPath: pcmPath,
        rate: pcm.rate,
        model: model!,
        voicePath: p.join(dir.path, 'real_voz.raw'),
        musicPath: p.join(dir.path, 'real_musica.raw'),
      );
      expect(stats, isNotNull);
      final out = Platform.environment['SONDA_SEPARATION_OUT'];
      if (out != null) {
        for (final part in ['voz', 'musica']) {
          final raw = File(p.join(dir.path, 'real_$part.raw'))
              .readAsBytesSync();
          File(p.join(out, '$part.wav')).writeAsBytesSync([
            ...wavHeader(raw.length ~/ 4, rate: separationRate),
            ...raw,
          ]);
        }
        File(p.join(out, 'stats.txt')).writeAsStringSync(
          'voz ${stats!.voiceDb} música ${stats.musicDb}\n'
          '${[for (var t = 0.0; t < stats.seconds; t += 0.5) stats.activityAt(t).toStringAsFixed(1)].join(' ')}\n',
        );
      }
    },
    skip: skip ?? (song == null ? 'SONDA_SEPARATION_SONG no definido' : null),
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
