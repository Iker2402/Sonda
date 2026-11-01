// Finding the parts of a song (intro, verses, choruses, bridge, outro).
// The synthetic song below has a known structure; a real song can be given
// with SONDA_STRUCTURE_SONG (a WAV or anything ffmpeg reads) and, to split
// its voice, SONDA_SEPARATION_MODEL (+ SONDA_SHERPA_LIB on Linux).
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/services/fusion/fusion_engine.dart';
import 'package:sonda/services/fusion/rhythm.dart';
import 'package:sonda/services/fusion/separation.dart';
import 'package:sonda/services/fusion/structure.dart';

import 'separation_test.dart' show modelFrom, readRaw;

const _rate = 11025;
const _bpm = 120.0;
const _lead = 0.5; // silence before bar 0

/// Chords as MIDI notes, one per bar.
const _verse = [
  [57, 60, 64], // Am
  [53, 57, 60], // F
  [48, 52, 55], // C
  [55, 59, 62], // G
];
const _chorus = [
  [53, 57, 60], // F
  [55, 59, 62], // G
  [52, 55, 59], // Em
  [57, 60, 64], // Am
];
const _bridge = [
  [50, 53, 57], // Dm
  [52, 55, 59], // Em
];

/// (kind, bars) of the synthetic song.
const _plan = [
  ('intro', 4),
  ('verse', 8),
  ('chorus', 8),
  ('verse', 8),
  ('chorus', 8),
  ('bridge', 4),
  ('chorus', 8),
  ('outro', 4),
];

double _hz(int midi) => 440 * pow(2, (midi - 69) / 12).toDouble();

/// The music (no voice) of the planned song, and where the voice sings.
(Float32List, StemStats) synthSong() {
  const barSec = 4 * 60 / _bpm;
  final bars = _plan.fold<int>(0, (a, s) => a + s.$2);
  final total = _lead + bars * barSec + 1;
  final n = (total * _rate).round();
  final x = Float32List(n);
  final rnd = Random(3);
  final steps = (total / stemStepSec).ceil();
  final voice = Float32List(steps)..fillRange(0, steps, 1e-4);
  var bar = 0;
  for (final (kind, len) in _plan) {
    for (var k = 0; k < len; k++, bar++) {
      final chords = switch (kind) {
        'chorus' => _chorus,
        'bridge' => _bridge,
        _ => _verse,
      };
      final chord = chords[k % chords.length];
      final t0 = _lead + bar * barSec;
      final drums = kind == 'verse' || kind == 'chorus';
      final loud = kind == 'chorus' ? 1.0 : (drums ? 0.6 : 0.3);
      final sings = kind == 'verse' || kind == 'chorus';
      if (sings) {
        // The voice rests a little at the end of every second bar.
        final until = k.isOdd ? barSec - 0.4 : barSec;
        for (
          var i = (t0 / stemStepSec).ceil();
          i < ((t0 + until) / stemStepSec).floor();
          i++
        ) {
          voice[i] = kind == 'chorus' ? 0.2 : 0.12;
        }
      }
      for (var i = 0; i < (barSec * _rate).round(); i++) {
        final t = i / _rate;
        final at = (t0 * _rate).round() + i;
        if (at >= n) break;
        final beat = t % 0.5;
        final beatNo = (t / 0.5).floor();
        var s = 0.0;
        // Pad: the chord, a bit brighter in the chorus.
        for (final m in chord) {
          final f = _hz(m);
          s += 0.08 * loud * sin(2 * pi * f * t);
          if (kind == 'chorus') s += 0.04 * sin(2 * pi * 2 * f * t);
        }
        // Bass on the root, every beat.
        s += 0.2 * loud * sin(2 * pi * _hz(chord[0] - 12) * t) * exp(-beat * 3);
        if (drums) {
          if (beatNo.isEven && beat < 0.15) {
            final kick =
                sin(2 * pi * (55 + 90 * exp(-beat * 40)) * beat) *
                exp(-beat * 25);
            s += (beatNo == 0 ? 0.6 : 0.45) * kick;
          }
          if (beatNo.isOdd && beat < 0.1) {
            s += 0.25 * (rnd.nextDouble() - 0.5) * exp(-beat * 30);
          }
          final eighth = t % 0.25;
          final hat = kind == 'chorus' ? 0.12 : 0.06;
          if (eighth < 0.03) s += hat * (rnd.nextDouble() - 0.5);
        }
        x[at] += s;
      }
    }
  }
  final stats = StemStats(
    frames: (total * separationRate).round(),
    voiceLevel: voice,
    voiceDb: 20 * log(0.2) / ln10,
    musicDb: -18,
  );
  return (x, stats);
}

Future<Float32List> decodeMono(String path, int rate) async {
  final r = await Process.run('ffmpeg', [
    '-v',
    'error',
    '-i',
    path,
    '-ac',
    '1',
    '-ar',
    '$rate',
    '-f',
    'f32le',
    '-',
  ], stdoutEncoding: null);
  if (r.exitCode != 0) throw StateError('${r.stderr}');
  final b = Uint8List.fromList(r.stdout as List<int>);
  return Float32List.view(b.buffer, 0, b.lengthInBytes ~/ 4);
}

void main() {
  structureLog = print;
  test('finds the parts of a song with a known structure', () {
    final (music, voice) = synthSong();
    // The beat grid starts on the third beat of the first bar: the analysis
    // has to find the downbeat itself.
    const rhythm = RhythmInfo(bpm: _bpm, beatSec: _lead + 1.0, key: 21);
    final map = analyzeStructure(
      mono: music,
      rate: _rate,
      rhythm: rhythm,
      voice: voice,
    );
    // ignore: avoid_print
    print('${map.summary}  (primer compás ${map.firstBar} s)');
    // Bar 0 of the map is bar 1 of the song.
    expect(map.firstBar, closeTo(_lead + 2, 0.01));
    final starts = [for (final s in map.sections) s.startBar];
    expect(starts, [0, 3, 11, 19, 27, 35, 39, 47]);
    expect(map.sections.map((s) => s.kind.name).toList(), [
      for (final s in _plan) s.$1,
    ]);
    final choruses = map.of(SectionKind.chorus).toList();
    expect(choruses.map((s) => s.group).toSet().length, 1);
    final verses = map.of(SectionKind.verse).toList();
    expect(verses[0].group, verses[1].group);
    expect(choruses.first.energy, greaterThan(verses.first.energy));
    expect(choruses.first.sung, isTrue);
    expect(map.of(SectionKind.bridge).single.sung, isFalse);
    // The map survives the cache.
    final again = SongMap.fromJson(map.toJson());
    expect(again.summary, map.summary);
    expect(again.barTime(4), closeTo(map.barTime(4), 1e-9));
  });

  test('also with the beat grid found by the rhythm analysis', () {
    final (music, voice) = synthSong();
    final rhythm = analyzeRhythm(music, _rate);
    expect(rhythm.bpm, closeTo(_bpm, 1));
    final map = analyzeStructure(
      mono: music,
      rate: _rate,
      rhythm: rhythm,
      voice: voice,
    );
    // ignore: avoid_print
    print('${map.summary}  (primer compás ${map.firstBar} s)');
    expect(
      (map.firstBar - _lead) % 2,
      anyOf(lessThan(0.06), greaterThan(1.94)),
    );
    expect(map.of(SectionKind.chorus).length, 3);
  });

  test('a short loop is one part', () {
    final x = Float32List(_rate * 6);
    for (var i = 0; i < x.length; i++) {
      x[i] = 0.3 * sin(2 * pi * 220 * i / _rate);
    }
    final map = analyzeStructure(
      mono: x,
      rate: _rate,
      rhythm: const RhythmInfo(bpm: 120, beatSec: 0, key: 0),
    );
    expect(map.sections, hasLength(1));
  });

  final song = Platform.environment['SONDA_STRUCTURE_SONG'];
  final model = modelFrom(Platform.environment['SONDA_SEPARATION_MODEL']);
  test(
    'a real song',
    () async {
      final mono = await decodeMono(song!, _rate);
      final rhythm = analyzeRhythm(mono, _rate);
      StemStats? stats;
      Float32List music = mono;
      Float32List? voiceMono;
      if (model != null) {
        final dir = await Directory.systemTemp.createTemp('sonda estructura');
        final wav = p.join(dir.path, 'cancion.pcm');
        final r = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-i',
          song,
          '-ac',
          '2',
          '-ar',
          '44100',
          '-f',
          's16le',
          wav,
        ]);
        expect(r.exitCode, 0);
        final voicePath = p.join(dir.path, 'voz.raw');
        final musicPath = p.join(dir.path, 'musica.raw');
        stats = await separateSong(
          pcmPath: wav,
          rate: 44100,
          model: model,
          voicePath: voicePath,
          musicPath: musicPath,
        );
        final out = Platform.environment['SONDA_STRUCTURE_OUT'];
        if (out != null) {
          File(voicePath).copySync(p.join(out, 'voz.raw'));
          File(musicPath).copySync(p.join(out, 'musica.raw'));
        }
        Float32List down(String path) {
          final m = StereoPcm(readRaw(path), separationRate);
          final step = separationRate / _rate;
          final out = Float32List((m.frames / step).floor());
          for (var i = 0; i < out.length; i++) {
            final f = (i * step).round().clamp(0, m.frames - 1);
            out[i] = (m.data[f * 2] + m.data[f * 2 + 1]) / 65536;
          }
          return out;
        }

        music = down(musicPath);
        voiceMono = down(voicePath);
        await dir.delete(recursive: true);
      }
      final map = analyzeStructure(
        mono: music,
        rate: _rate,
        rhythm: rhythm,
        voice: stats,
        voiceMono: voiceMono,
      );
      // ignore: avoid_print
      print(
        '${rhythm.bpm.toStringAsFixed(1)} bpm, ${rhythm.keyName}, '
        'primer compás ${map.firstBar.toStringAsFixed(2)} s, '
        '${map.barSec.toStringAsFixed(2)} s por compás',
      );
      for (final s in map.sections) {
        // ignore: avoid_print
        print(
          '${map.barTime(s.startBar).toStringAsFixed(1).padLeft(6)} s '
          '${s.kind.name.padRight(12)} ${s.bars.toString().padLeft(2)} compases '
          'grupo ${s.group} energía ${s.energy.toStringAsFixed(2)} '
          'voz ${s.voice.toStringAsFixed(2)}',
        );
      }
      expect(map.sections, isNotEmpty);
    },
    skip: song == null ? 'SONDA_STRUCTURE_SONG no definido' : null,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
