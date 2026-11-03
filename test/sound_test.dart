import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/audio_quality.dart';
import 'package:sonda/models/song.dart';
import 'package:sonda/services/sound_service.dart';
import 'package:sonda/ui/group_screen.dart';

void main() {
  group('SoundService', () {
    test(
      'a quiet song is boosted before the limiter, with nothing else on',
      () {
        final g = SoundService.buildGraph(boostDb: 6)!;
        final vol = g.indexOf('volume=6.00dB');
        expect(vol, greaterThan(0));
        expect(g.indexOf('alimiter'), greaterThan(vol));
        expect(SoundService.buildGraph(boostDb: 0), isNull);
        // With the equalizer the boost adds to its preamp.
        final eq = SoundService.buildGraph(
          eqGains: const [4, 0, 0, 0, 0],
          preampDb: -2,
          boostDb: 5,
        )!;
        expect(eq, contains('volume=3.00dB'));
      },
    );

    test('nothing on: no filter graph at all', () {
      expect(SoundService.buildGraph(), isNull);
      expect(SoundService.buildGraph(eqGains: [0, 0, 0, 0, 0]), isNull);
      expect(SoundService.buildGraph(realce: 0.5, realceHz: 0), isNull);
    });

    test('equalizer graph: only the bands that move, then the limiter', () {
      final g = SoundService.buildGraph(
        eqGains: [6, 0, 0, 0, -3],
        preampDb: -3,
      )!;
      expect(
        g,
        startsWith('[in]aformat=channel_layouts=stereo,aresample=48000'),
      );
      expect(g, contains('volume=-3.00dB'));
      expect(g, contains('equalizer=f=60:t=o:w=1.0:g=6.0'));
      expect(g, contains('equalizer=f=14000:t=o:w=1.0:g=-3.0'));
      expect(g, isNot(contains('f=910')));
      expect(
        g,
        endsWith('alimiter=limit=0.966:attack=1.5:release=80:level=0[out]'),
      );
    });

    test('Realce works from the octave under the cut, adds above it', () {
      final g = SoundService.buildGraph(realce: 0.5, realceHz: 16000)!;
      expect(g, contains('highpass=f=8000:p=2,highpass=f=8000:p=2,aeval'));
      expect('highpass=f=16000:p=2'.allMatches(g).length, 3);
      expect(g, contains('volume=2.000[rx]'));
      expect(g, contains('[rd][rx]amix=inputs=2:normalize=0'));
    });

    test('360° graph uses the filter file and the right afir options', () {
      final a = SoundService.buildGraph(irPath: '/tmp/s.wav')!;
      expect(a, contains('amovie=filename=/tmp/s.wav[ir]'));
      expect(a, contains('[sq][ir]afir=irnorm=-1'));
      final b = SoundService.buildGraph(
        irPath: '/tmp/s.wav',
        afirStyle: 'gtype',
      )!;
      expect(b, contains('afir=gtype=none'));
    });

    test('paths are escaped for a filter graph', () {
      expect(
        SoundService.ffEscapePath(r"C:\Users\Iker O'Neil\a[1],b;c.wav"),
        r"C\\:/Users/Iker O\\\'Neil/a\[1\]\,b\;c.wav",
      );
    });

    test('mpv gets the graph length-prefixed in bytes', () {
      expect(SoundService.wrapGraph('añ'), 'lavfi=graph=%3%añ');
    });

    test('every preset has five bands within range', () {
      for (final p in SoundService.presets.values) {
        expect(p.length, 5);
        for (final v in p) {
          expect(v, inInclusiveRange(SoundService.minDb, SoundService.maxDb));
        }
      }
    });

    test('360° filters keep the loudness at every intensity', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final data = await SpaceData.load();
      for (final rate in [44100, 48000]) {
        final r = data.rates[rate]!;
        expect(r.taps, 4096);
        for (final amount in [0.0, 0.5, 1.0]) {
          final ir = SoundService.mixSpace(r, amount);
          expect(ir.length, 4 * r.taps);
          // Peak below full scale, energy in a sane range.
          var peak = 0.0, energy = 0.0;
          for (final v in ir) {
            peak = max(peak, v.abs());
            energy += v * v;
          }
          expect(peak, lessThan(1.0));
          expect(energy / 2, inInclusiveRange(0.5, 2.5));
        }
      }
    });

    test('a 4-channel float WAV has the right header and size', () {
      final w = SoundService.floatWav(Float32List(4 * 10), 4, 48000);
      expect(String.fromCharCodes(w.sublist(0, 4)), 'RIFF');
      expect(w.length, 44 + 4 * 10 * 4);
      expect(ByteData.sublistView(w).getUint16(22, Endian.little), 4);
    });
  });

  group('calidad real', () {
    // White noise through a steep low-pass, like an encoder's cut.
    Int16List noise(int rate, double cutHz, {double seconds = 6}) {
      final rnd = Random(4);
      final n = (rate * seconds).round();
      final x = Float64List(n);
      for (var i = 0; i < n; i++) {
        x[i] = rnd.nextDouble() * 2 - 1;
      }
      if (cutHz >= rate / 2) {
        return Int16List.fromList([for (final v in x) (v * 8000).round()]);
      }
      const taps = 511;
      final h = Float64List(taps);
      final fc = cutHz / rate;
      for (var k = 0; k < taps; k++) {
        final m = k - taps ~/ 2;
        final sinc = m == 0 ? 2 * fc : sin(2 * pi * fc * m) / (pi * m);
        final w =
            0.42 -
            0.5 * cos(2 * pi * k / (taps - 1)) +
            0.08 * cos(4 * pi * k / (taps - 1));
        h[k] = sinc * w;
      }
      final out = Int16List(n);
      for (var i = 0; i < n; i++) {
        var acc = 0.0;
        for (var k = 0; k < taps && k <= i; k++) {
          acc += h[k] * x[i - k];
        }
        out[i] = (acc * 8000).round();
      }
      return out;
    }

    test('finds the cut of a 128 kbps-like file', () {
      final cut = detectCutoff(noise(44100, 16000), 44100)!;
      expect(cut, inInclusiveRange(15600, 16300));
    });

    test('full-band audio reports the top of the spectrum', () {
      expect(detectCutoff(noise(44100, 30000), 44100), 22050);
    });

    test('silence cannot be measured', () {
      expect(detectCutoff(Int16List(44100 * 4), 44100), isNull);
    });

    Song s(String file, {int? cut, int? kbps}) =>
        Song(
            id: 'x',
            title: 'Canción',
            artist: '',
            album: '',
            fileName: file,
            addedAt: 0,
          )
          ..cutoffHz = cut
          ..bitrateKbps = kbps;

    test('a 320 kbps mp3 cut at 16 kHz is a fake 320', () {
      final r = describeQuality(s('a.mp3', cut: 16000, kbps: 320))!;
      expect(r.fake, isTrue);
      expect(r.title, '320 kbps falso');
      expect(r.detail, contains('unos 128 kbps'));
    });

    test('a FLAC cut at 16 kHz is a fake FLAC', () {
      final r = describeQuality(s('a.flac', cut: 16000, kbps: 900))!;
      expect(r.fake, isTrue);
      expect(r.title, 'FLAC falso');
    });

    test('honest files are described, not accused', () {
      final full = describeQuality(s('a.mp3', cut: 20000, kbps: 320))!;
      expect(full.fake, isFalse);
      expect(full.level, QualityLevel.muyAlta);
      final cd = describeQuality(s('a.flac', cut: 22050, kbps: 900))!;
      expect(cd.level, QualityLevel.excelente);
      final yt = describeQuality(s('a.mp4', cut: 16000))!;
      expect(yt.fake, isFalse);
      expect(yt.level, QualityLevel.media);
      expect(yt.detail, contains('El audio del vídeo'));
      expect(describeQuality(s('a.mp3')), isNull);
    });

    test('a low bitrate file is rated by its bitrate too', () {
      final r = describeQuality(s('a.mp3', cut: 17300, kbps: 75))!;
      expect(r.fake, isFalse);
      expect(r.level, QualityLevel.muyBaja);
      expect(r.detail, contains('solo 75 kbps'));
      // 128 kbps AAC is worth more than 128 kbps mp3.
      final aac = describeQuality(s('a.m4a', cut: 19800, kbps: 160))!;
      expect(aac.level, QualityLevel.alta);
    });
  });

  group('grouping', () {
    Song song(String title, String artist, String album) => Song(
      id: title,
      title: title,
      artist: artist,
      album: album,
      fileName: '$title.mp3',
      addedAt: 0,
    );

    test('artists are merged ignoring case and spacing', () {
      final groups = groupByArtist([
        song('a', 'Rosalía', 'Motomami'),
        song('b', 'rosalía ', 'El mal querer'),
        song('c', 'Bad Bunny', ''),
      ]);
      expect(groups.map((g) => g.name), ['Bad Bunny', 'Rosalía']);
      expect(groups.last.songs.length, 2);
      expect(groups.last.subtitle, '2 canciones · 2 álbumes');
    });

    test('albums without a name go last as "Sin álbum"', () {
      final groups = groupByAlbum([
        song('a', 'X', ''),
        song('b', 'Y', 'Zeta'),
        song('c', 'Y', 'Alfa'),
      ]);
      expect(groups.map((g) => g.name), ['Alfa', 'Zeta', 'Sin álbum']);
      expect(groups.first.subtitle, 'Y · 1 canción');
    });
  });
}
