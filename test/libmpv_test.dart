// Checks a libmpv build can run Sonda's whole sound chain (EQ, Realce,
// 360°, limiter). Skipped unless SONDA_LIBMPV points at the library; CI runs
// it on Windows against the DLL that goes into the exe:
//   SONDA_LIBMPV=build/windows/x64/runner/Release/libmpv-2.dll
//   flutter test test/libmpv_test.dart
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/services/fusion/fusion_engine.dart';
import 'package:sonda/services/fusion/fusion_arrange.dart';
import 'package:sonda/services/fusion/fusion_render.dart';
import 'package:sonda/services/sound_service.dart';
import 'package:sonda/services/video_frames.dart';

void main() {
  final lib = Platform.environment['SONDA_LIBMPV'];
  final skip = lib == null || lib.isEmpty ? 'SONDA_LIBMPV no definido' : null;

  late Directory dir;
  late String irPath;

  setUpAll(() async {
    if (skip != null) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    MediaKit.ensureInitialized(libmpv: File(lib!).absolute.path);
    libmpvPath = File(lib).absolute.path;
    // A folder and a file name with everything a filter graph must escape.
    dir = await Directory.systemTemp.createTemp('sonda prueba ñ');
    final data = await SpaceData.load();
    final ir = SoundService.mixSpace(data.rates[48000]!, 0.5);
    irPath = p.join(dir.path, "espacio [1],a;b'c.wav");
    await File(irPath).writeAsBytes(SoundService.floatWav(ir, 4, 48000));
  });

  tearDownAll(() async {
    if (skip != null) return;
    await dir.delete(recursive: true).catchError((_) => dir);
  });

  test(
    'the full chain runs on this libmpv',
    () async {
      final r = await SoundService.probeMpv(irPath);
      expect(r, isNotNull, reason: 'libmpv no puede con la cadena completa');
      // ignore: avoid_print
      print('afir: ${r!.style}, soxr: ${r.soxr}');

      // A second of noise at -14 dBFS through everything, cranked up.
      final rnd = Random(7);
      final noise = Float32List(2 * 44100);
      for (var i = 0; i < noise.length; i++) {
        noise[i] = (rnd.nextDouble() - 0.5) * 0.7;
      }
      final input = p.join(dir.path, 'ruido.wav');
      await File(input).writeAsBytes(SoundService.floatWav(noise, 2, 44100));
      final graph = SoundService.buildGraph(
        eqGains: const [12, 6, 0, 6, 12],
        preampDb: 0,
        realce: 1,
        realceHz: 16000,
        irPath: irPath,
        afirStyle: r.style,
        soxr: r.soxr,
      )!;
      final out = p.join(dir.path, 'salida.wav');
      final ok = await SoundService.runMpvToFile(
        input,
        out,
        SoundService.wrapGraph(graph),
        soxr: r.soxr,
      );
      expect(ok, isTrue);
      final wav = readWav(File(out).readAsBytesSync());
      expect(wav.channels, 2);
      expect(wav.rate, 48000);
      var peak = 0.0, sum = 0.0;
      for (final v in wav.samples) {
        peak = max(peak, v.abs());
        sum += v * v;
      }
      final rms = sqrt(sum / wav.samples.length);
      // ignore: avoid_print
      print('pico ${peak.toStringAsFixed(3)}, rms ${rms.toStringAsFixed(3)}');
      expect(rms, greaterThan(0.02), reason: 'salió casi silencio');
      // The limiter holds even with +12 dB of EQ.
      expect(peak, lessThanOrEqualTo(SoundService.limiterCeiling + 0.01));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'FrameGrabber takes the exact frame asked for (cover picker)',
    () async {
      // Red for 3 s, then blue (one keyframe only, so the grabber must
      // decode up to the exact time): a frame on each side of the cut.
      // Make it with: ffmpeg -f lavfi -i "color=c=black:s=160x120:r=25:d=6,
      //   geq=r='if(lt(T,3),255,0)':g=0:b='if(lt(T,3),0,255)'"
      //   -c:v libx264 -g 250 -pix_fmt yuv420p rojo-azul.mp4
      final video = Platform.environment['SONDA_TEST_VIDEO']!;
      final g = FrameGrabber(video);
      try {
        for (final (at, red) in [
          (const Duration(milliseconds: 2800), true),
          (const Duration(milliseconds: 3200), false),
          (const Duration(milliseconds: 1000), true),
        ]) {
          final jpg = await g.at(at);
          expect(jpg, isNotNull, reason: 'sin fotograma en $at');
          final im = img.decodeJpg(jpg!)!;
          final px = im.getPixel(im.width ~/ 2, im.height ~/ 2);
          expect(
            red ? px.r > px.b : px.b > px.r,
            isTrue,
            reason: 'fotograma equivocado en $at: $px',
          );
        }
      } finally {
        g.dispose();
      }
    },
    skip:
        skip ??
        ((Platform.environment['SONDA_TEST_VIDEO'] ?? '').isEmpty
            ? 'SONDA_TEST_VIDEO no definido'
            : null),
    timeout: const Timeout(Duration(minutes: 1)),
  );

  group('fusion file', () {
    late String video, cover, wav;
    setUpAll(() async {
      if (skip != null) return;
      // The mixed sound: a 440 Hz tone.
      const frames = 4 * fusionRate;
      final pcm = Int16List(frames * 2);
      for (var i = 0; i < frames; i++) {
        final v = (sin(2 * pi * 440 * i / fusionRate) * 8000).round();
        pcm[2 * i] = v;
        pcm[2 * i + 1] = v;
      }
      wav = p.join(dir.path, 'mezcla [a];b.wav');
      await File(wav)
          .writeAsBytes([...wavHeader(frames), ...pcm.buffer.asUint8List()]);
      // A cover: plain green, so it is easy to find in the frames.
      cover = p.join(dir.path, "portada;1,x'.png");
      await File(cover).writeAsBytes(
        img.encodePng(
          img.Image(width: 200, height: 200)..clear(img.ColorRgb8(0, 255, 0)),
        ),
      );
      // A video: ffmpeg's moving test picture over the tone.
      video = p.join(dir.path, 'vídeo;a,b.mp4');
      final err = await encodeWithMpv(wav, [
        ('o', video),
        ('of', 'mp4'),
        ('ovc', 'libx264'),
        ('ovcopts', 'preset=ultrafast'),
        ('oac', 'aac'),
        (
          'lavfi-complex',
          'testsrc2=size=320x240:rate=30,trim=duration=4,format=yuv420p[vo];'
              '[aid1]anull[ao]',
        ),
      ]);
      expect(err, isNull);
    });

    // Four seconds: the first song's picture for a second and a half,
    // the second's until 3 s, the first's again (from its 3.5 s).
    const cuts = [
      VisualCut(0, 0, 1.5, 0),
      VisualCut(1, 1.5, 3, 0.5),
      VisualCut(0, 3, 4, 3.5),
    ];

    Future<String> render(String name, FusionVisual a, FusionVisual b) async {
      final out = p.join(dir.path, name);
      final progress = <double>[];
      await renderFusionFile(
        FusionRenderJob(
          wavPath: wav,
          outPath: out,
          visuals: [a, b],
          cuts: cuts,
          durationSec: 4,
          workDir: dir.path,
          width: 320,
          height: 180,
        ),
        onProgress: progress.add,
      );
      expect(File(out).existsSync(), isTrue);
      return out;
    }

    test(
      'the picture follows the parts: video, cover, video',
      () async {
        final out = await render(
          'fusión;1.mp4',
          FusionVisual(video: video),
          FusionVisual(image: cover),
        );
        final bytes = File(out).readAsBytesSync();
        expect(_has(bytes, 'avc1'), isTrue, reason: 'sin vídeo H.264');
        expect(_has(bytes, 'mp4a'), isTrue, reason: 'sin sonido AAC');
        await _checkSound(out, dir.path);

        final frames = await _frames(out, dir.path);
        expect(frames.count, inInclusiveRange(118, 122));
        final early = frames.greenness(15);
        final middle = frames.greenness(65);
        final late = frames.greenness(105);
        // ignore: avoid_print
        print('verde: $early, $middle, $late');
        // Green is the cover (0 = pure green).
        expect(early, greaterThan(50));
        expect(middle, lessThan(25));
        expect(late, greaterThan(50));
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'cover first, then the video from where the plan says',
      () async {
        final out = await render(
          'fusión 2.mp4',
          FusionVisual(image: cover),
          FusionVisual(video: video),
        );
        final frames = await _frames(out, dir.path);
        expect(frames.count, inInclusiveRange(118, 122));
        expect(frames.greenness(15), lessThan(25));
        expect(frames.greenness(65), greaterThan(50));
        expect(frames.greenness(105), lessThan(25));
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'no pictures: just the sound',
      () async {
        final out = await render(
          'fusión.m4a',
          const FusionVisual(),
          const FusionVisual(),
        );
        final bytes = File(out).readAsBytesSync();
        expect(_has(bytes, 'mp4a'), isTrue);
        expect(_has(bytes, 'avc1'), isFalse);
        await _checkSound(out, dir.path);
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

bool _has(Uint8List bytes, String tag) {
  final t = tag.codeUnits;
  outer:
  for (var i = 0; i + t.length <= bytes.length; i++) {
    for (var j = 0; j < t.length; j++) {
      if (bytes[i + j] != t[j]) continue outer;
    }
    return true;
  }
  return false;
}

/// The sound of [file] is the four seconds of tone.
Future<void> _checkSound(String file, String dir) async {
  final out = p.join(dir, 'sonido.wav');
  final err = await encodeWithMpv(file, [
    ('o', out),
    ('of', 'wav'),
    ('oac', 'pcm_s16le'),
    ('vid', 'no'),
  ]);
  expect(err, isNull);
  final wav = readWav(File(out).readAsBytesSync());
  final seconds = wav.samples.length / wav.channels / wav.rate;
  expect(seconds, closeTo(4, 0.1));
  var sum = 0.0;
  for (final v in wav.samples) {
    sum += v * v;
  }
  final rms = sqrt(sum / wav.samples.length);
  expect(rms, closeTo(8000 / 32768 / sqrt2, 0.03));
}

/// The frames of [file], as raw YUV 4:2:0.
Future<_Frames> _frames(String file, String dir) async {
  final out = p.join(dir, 'fotogramas.y4m');
  final err = await encodeWithMpv(file, [
    ('o', out),
    ('of', 'yuv4mpegpipe'),
    ('ovc', 'rawvideo'),
    ('aid', 'no'),
  ]);
  expect(err, isNull);
  return _Frames(File(out).readAsBytesSync());
}

class _Frames {
  _Frames(this.bytes) {
    final end = bytes.indexOf(10);
    final header = String.fromCharCodes(bytes.sublist(0, end));
    for (final part in header.split(' ')) {
      if (part.startsWith('W')) width = int.parse(part.substring(1));
      if (part.startsWith('H')) height = int.parse(part.substring(1));
    }
    start = end + 1;
  }

  final Uint8List bytes;
  int width = 0, height = 0, start = 0;

  int get frameSize => 6 + width * height * 3 ~/ 2;
  int get count => (bytes.length - start) ~/ frameSize;

  /// How far frame [i]'s average colour is from pure green (0 = green).
  double greenness(int i) {
    final y = start + i * frameSize + 6;
    final cw = width ~/ 2, ch = height ~/ 2;
    final u = y + width * height, v = u + cw * ch;
    var su = 0.0, sv = 0.0;
    for (var k = 0; k < cw * ch; k++) {
      su += bytes[u + k];
      sv += bytes[v + k];
    }
    su /= cw * ch;
    sv /= cw * ch;
    // Pure green in BT.601: U 54, V 34.
    return sqrt(pow(su - 54, 2) + pow(sv - 34, 2));
  }
}

/// Minimal WAV reader: 16/24/32-bit PCM and 32-bit float, interleaved.
({int channels, int rate, Float64List samples}) readWav(Uint8List b) {
  final d = ByteData.sublistView(b);
  var pos = 12, channels = 0, rate = 0, bits = 0, format = 0;
  while (pos + 8 <= b.length) {
    final id = String.fromCharCodes(b.sublist(pos, pos + 4));
    var size = d.getUint32(pos + 4, Endian.little);
    if (id == 'fmt ') {
      format = d.getUint16(pos + 8, Endian.little);
      channels = d.getUint16(pos + 10, Endian.little);
      rate = d.getUint32(pos + 12, Endian.little);
      bits = d.getUint16(pos + 22, Endian.little);
      if (format == 0xFFFE) format = d.getUint16(pos + 32, Endian.little);
    } else if (id == 'data') {
      // mpv may leave the size unset when it writes as it goes.
      if (size == 0 || size == 0xFFFFFFFF || pos + 8 + size > b.length) {
        size = b.length - pos - 8;
      }
      final bytes = bits ~/ 8;
      final n = size ~/ bytes;
      final s = Float64List(n);
      for (var i = 0; i < n; i++) {
        final o = pos + 8 + i * bytes;
        s[i] = switch ((format, bits)) {
          (3, 32) => d.getFloat32(o, Endian.little),
          (3, 64) => d.getFloat64(o, Endian.little),
          (1, 16) => d.getInt16(o, Endian.little) / 32768,
          (1, 24) =>
            ((b[o] | b[o + 1] << 8 | b[o + 2] << 16) << 8).toSigned(32) /
                2147483648,
          (1, 32) => d.getInt32(o, Endian.little) / 2147483648,
          _ => throw UnsupportedError('WAV $format/$bits'),
        };
      }
      return (channels: channels, rate: rate, samples: s);
    }
    pos += 8 + size + (size & 1);
  }
  throw const FormatException('WAV sin datos');
}
