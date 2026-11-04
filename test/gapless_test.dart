// The PC engine (libmpv through just_audio_media_kit) plays a song queued
// inside the same player straight after the current one, with no gap: the
// mechanism behind «sin silencios entre canciones» (MusicHandler, 1.19).
// Skipped unless SONDA_LIBMPV points at the library, like libmpv_test.dart:
//   SONDA_LIBMPV=/usr/lib/x86_64-linux-gnu/libmpv.so.2 \
//     flutter test test/gapless_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/services/sound_service.dart';

void main() {
  final lib = Platform.environment['SONDA_LIBMPV'];
  final skip = lib == null || lib.isEmpty ? 'SONDA_LIBMPV no definido' : null;
  late Directory dir;

  setUpAll(() async {
    if (skip != null) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    MediaKit.ensureInitialized(libmpv: File(lib!).absolute.path);
    JustAudioMediaKit.ensureInitialized(linux: true, windows: true);
    JustAudioMediaKit.prefetchPlaylist = true;
    // As in main.dart: no pitch control (its scaletempo filter would fade
    // in every song and replace Sonda's sound chain).
    JustAudioMediaKit.pitch = false;
    dir = await Directory.systemTemp.createTemp('sonda gapless');
  });

  tearDownAll(() async {
    if (skip != null) return;
    await dir.delete(recursive: true).catchError((_) => dir);
  });

  Future<String> tone(String name, double hz, double seconds) async {
    const rate = 44100;
    final n = (seconds * rate).round();
    final data = Float32List(n * 2);
    for (var i = 0; i < n; i++) {
      final v = 0.3 * sin(2 * pi * hz * i / rate);
      data[i] = v; // floatWav takes one channel after the other
      data[n + i] = v;
    }
    final path = p.join(dir.path, name);
    await File(path).writeAsBytes(SoundService.floatWav(data, 2, rate));
    return path;
  }

  test(
    'a queued song starts on the exact sample the current one ends',
    () async {
      final a = await tone('a.wav', 440, 2);
      final b = await tone('b.wav', 660, 2);
      final out = p.join(dir.path, 'salida.wav');
      // The engine writes what it plays to a file, as fast as it can.
      JustAudioMediaKit.onPlayerCreated = (mp) {
        final np = mp.platform as NativePlayer;
        np.setProperty('ao', 'pcm');
        np.setProperty('ao-pcm-file', out);
        np.setProperty('ao-pcm-waveheader', 'yes');
        np.setProperty('untimed', 'yes');
      };
      addTearDown(() => JustAudioMediaKit.onPlayerCreated = null);
      final player = AudioPlayer();
      addTearDown(player.dispose);
      await player.setAudioSource(AudioSource.file(a));
      await player.addAudioSource(AudioSource.file(b, tag: 'siguiente-1'));
      expect(player.audioSources.length, 2);

      final moved = player.currentIndexStream.firstWhere((i) => i == 1);
      unawaited(player.play());
      await moved.timeout(const Duration(seconds: 10));
      expect(player.sequence[player.currentIndex!].tag, 'siguiente-1');

      // What already played leaves the list; the song carries on.
      await player.removeAudioSourceRange(0, 1);
      expect(player.audioSources.length, 1);
      expect(player.currentIndex, 0);
      await player.processingStateStream
          .firstWhere((s) => s == ProcessingState.completed)
          .timeout(const Duration(seconds: 10));
      await player.stop();

      final pcm = _readWav(await File(out).readAsBytes());
      final seconds = pcm.length / 44100;
      // Both songs, back to back: 4 s, not a millisecond of silence more.
      expect(seconds, closeTo(4.0, 0.03));
      // No hole anywhere: never more than 2 near-zero samples in a row
      // (a tone only touches zero for one sample when it crosses it).
      var run = 0, longest = 0, where = 0;
      for (var i = 2205; i < pcm.length - 2205; i++) {
        if (pcm[i].abs() < 1e-3) {
          run++;
          if (run > longest) {
            longest = run;
            where = i;
          }
        } else {
          run = 0;
        }
      }
      expect(
        longest,
        lessThanOrEqualTo(2),
        reason:
            'hueco de $longest muestras en ${where / 44100} s: '
            '${pcm.sublist(where - 12, where + 6).map((v) => v.toStringAsFixed(4)).join(' ')}',
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 40)),
  );
}

/// First channel of a 16-bit or float WAV, as -1..1 samples.
List<double> _readWav(Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  var pos = 12, channels = 2, bits = 16, format = 1;
  while (pos + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
    var size = bd.getUint32(pos + 4, Endian.little);
    if (id == 'fmt ') {
      format = bd.getUint16(pos + 8, Endian.little);
      channels = bd.getUint16(pos + 10, Endian.little);
      bits = bd.getUint16(pos + 22, Endian.little);
    } else if (id == 'data') {
      // ao_pcm leaves the size open while writing: take what is there.
      if (size == 0 || pos + 8 + size > bytes.length) {
        size = bytes.length - pos - 8;
      }
      final step = channels * bits ~/ 8;
      final out = <double>[];
      for (var o = pos + 8; o + step <= pos + 8 + size; o += step) {
        out.add(
          format == 3 || (format == 0xFFFE && bits == 32)
              ? bd.getFloat32(o, Endian.little)
              : bd.getInt16(o, Endian.little) / 32768,
        );
      }
      return out;
    }
    pos += 8 + size + (size.isOdd ? 1 : 0);
  }
  return const [];
}
