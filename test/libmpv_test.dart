// Checks a libmpv build can run Sonda's whole sound chain (EQ, Realce,
// 360°, limiter). Skipped unless SONDA_LIBMPV points at the library; CI runs
// it on Windows against the DLL that goes into the exe:
//   SONDA_LIBMPV=build/windows/x64/runner/Release/libmpv-2.dll
//   flutter test test/libmpv_test.dart
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/services/sound_service.dart';

void main() {
  final lib = Platform.environment['SONDA_LIBMPV'];
  final skip = lib == null || lib.isEmpty ? 'SONDA_LIBMPV no definido' : null;

  late Directory dir;
  late String irPath;

  setUpAll(() async {
    if (skip != null) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    MediaKit.ensureInitialized(libmpv: File(lib!).absolute.path);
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
