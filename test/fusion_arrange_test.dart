// The new fusion: a plan of whole parts of two songs taking turns, and the
// sound it makes. The synthetic tests check the plan's timing; with
// SONDA_FUSION_SONGS (two files, separated by ';') and a separation model
// (see separation_test.dart) it makes real fusions into
// SONDA_FUSION_OUT.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/services/fusion/drums.dart';
import 'package:sonda/services/fusion/fusion_arrange.dart';
import 'package:sonda/services/fusion/fusion_engine.dart';
import 'package:sonda/services/fusion/rhythm.dart';
import 'package:sonda/services/fusion/separation.dart';
import 'package:sonda/services/fusion/structure.dart';

import 'separation_test.dart' show modelFrom, readRaw;

/// A song map with the given parts (kind, bars, energy, voice).
SongMap fakeMap(
  double bpm,
  List<(SectionKind, int, double, double)> parts, {
  int key = 0,
}) {
  final sections = <SongSection>[];
  var bar = 0;
  final energy = <double>[], voice = <double>[];
  final groups = <SectionKind, int>{};
  for (final (k, n, e, v) in parts) {
    sections.add(
      SongSection(
        startBar: bar,
        endBar: bar + n,
        kind: k,
        group: groups.putIfAbsent(k, () => groups.length),
        energy: e,
        voice: v,
        key: key,
      ),
    );
    for (var i = 0; i < n; i++) {
      energy.add(e);
      voice.add(v);
    }
    bar += n;
  }
  return SongMap(
    bpm: bpm,
    firstBar: 0.5,
    bars: bar,
    sections: sections,
    barEnergy: Float32List.fromList(energy),
    barVoice: Float32List.fromList(voice),
    key: key,
  );
}

const _pop = [
  (SectionKind.intro, 4, 0.3, 0.0),
  (SectionKind.verse, 16, 0.5, 0.8),
  (SectionKind.chorus, 8, 0.9, 0.9),
  (SectionKind.verse, 8, 0.5, 0.8),
  (SectionKind.chorus, 8, 0.9, 0.9),
  (SectionKind.bridge, 8, 0.4, 0.2),
  (SectionKind.chorus, 16, 1.0, 0.9),
  (SectionKind.outro, 4, 0.2, 0.0),
];

FusionSong fakeSong(double bpm, {int key = 0}) {
  final map = fakeMap(bpm, _pop, key: key);
  final steps = (map.barTime(map.bars) / stemStepSec).ceil() + 20;
  final level = Float32List(steps);
  for (var i = 0; i < steps; i++) {
    final bar = ((i * stemStepSec - map.firstBar) / map.barSec).floor();
    level[i] = bar >= 0 && bar < map.bars ? 0.1 * map.barVoice[bar] : 0;
  }
  return FusionSong(
    map: map,
    rhythm: RhythmInfo(bpm: bpm, beatSec: 0.5, key: key, keyStrength: 0.2),
    duration: map.barTime(map.bars) + 1,
    loudDb: -14,
    stats: StemStats(
      frames: steps * 2205,
      voiceLevel: level,
      voiceDb: -20,
      musicDb: -18,
    ),
  );
}

void checkPlan(Arrangement a, List<FusionSong> songs) {
  expect(a.clips, isNotEmpty);
  for (final c in a.clips) {
    expect(c.outEnd, greaterThan(c.outStart), reason: '${c.stem}');
    expect(c.srcStart, greaterThanOrEqualTo(-0.001), reason: '${c.stem}');
    if (c.song >= 0) {
      final used = c.srcStart + c.length * c.speed;
      expect(used, lessThanOrEqualTo(songs[c.song].duration + 0.01));
    }
  }
  // The parts shown follow one another without holes or overlaps.
  for (var i = 1; i < a.blocks.length; i++) {
    expect(
      a.blocks[i].start,
      closeTo(a.blocks[i - 1].end, 0.6),
      reason: 'hueco entre ${a.blocks[i - 1].label} y ${a.blocks[i].label}',
    );
  }
  expect(a.blocks.first.start, 0);
  // Something sounds all the time (a stop leaves half a beat).
  for (var t = 0.0; t < a.duration - 0.5; t += 0.25) {
    final on = a.clips.any((c) => c.outStart <= t + 0.3 && c.end >= t - 0.3);
    expect(on, isTrue, reason: 'silencio en $t s');
  }
  // The pictures cover everything.
  expect(a.visuals.first.outStart, 0);
  expect(a.visuals.last.outEnd, closeTo(a.duration, 0.01));
  for (var i = 1; i < a.visuals.length; i++) {
    expect(a.visuals[i].outStart, closeTo(a.visuals[i - 1].outEnd, 0.6));
  }
}

String describe(Arrangement a) => [
  for (final b in a.blocks)
    '${b.start.toStringAsFixed(1).padLeft(6)} ${b.song} '
        '${b.label.padRight(18)}${b.move == null ? '' : moveName(b.move!)}',
].join('\n');

void main() {
  if (Platform.environment['SONDA_STRUCTURE_LOG'] != null) {
    structureLog = print;
  }
  test('two songs take turns, within the length asked for', () {
    final songs = [fakeSong(120), fakeSong(126, key: 7)];
    for (final length in FusionLength.values) {
      for (var seed = 0; seed < 6; seed++) {
        final a = arrangeFusion(songs, length: length, seed: seed);
        checkPlan(a, songs);
        final range = lengthRange(length);
        expect(a.duration, lessThan(range.max + 25), reason: '$length $seed');
        expect(a.blocks.map((b) => b.song).toSet(), {0, 1});
        if (seed == 0 && length == FusionLength.normal) {
          // ignore: avoid_print
          print(describe(a));
        }
      }
    }
  });

  test('close tempos and keys get a mashup chorus', () {
    final songs = [fakeSong(120), fakeSong(122, key: 0)];
    final a = arrangeFusion(songs, seed: 0);
    checkPlan(a, songs);
    expect(a.hasMashup, isTrue);
    final voice = a.clips.firstWhere(
      (c) => c.stem == Stem.voice && c.song == 1 && c.speed != 1,
    );
    expect(voice.speed, closeTo(120 / 122, 1e-6));
  });

  test('far tempos: no mashup, no blend', () {
    final songs = [fakeSong(90), fakeSong(128, key: 5)];
    for (var seed = 0; seed < 8; seed++) {
      final a = arrangeFusion(songs, seed: seed);
      checkPlan(a, songs);
      expect(a.hasMashup, isFalse);
      expect(a.moves.contains(Move.blend), isFalse);
    }
  });

  test('a short render sounds and stays under full scale', () async {
    final dir = await Directory.systemTemp.createTemp('sonda fusión');
    try {
      final songs = [fakeSong(120), fakeSong(122)];
      final sources = <SongSources>[];
      for (var s = 0; s < 2; s++) {
        final secs = songs[s].duration;
        final frames = (secs * fusionRate).round();
        final full = Int16List(frames * 2), voice = Int16List(frames * 2);
        for (var i = 0; i < frames; i++) {
          final t = i / fusionRate;
          final m = 0.3 * sin(2 * pi * (s == 0 ? 220 : 330) * t);
          final v = 0.3 * sin(2 * pi * 440 * t) * (sin(2 * pi * t) > 0 ? 1 : 0);
          full[i * 2] = ((m + v) * 32767).round();
          full[i * 2 + 1] = full[i * 2];
          voice[i * 2] = (v * 32767).round();
          voice[i * 2 + 1] = voice[i * 2];
        }
        final music = Int16List(frames * 2);
        for (var i = 0; i < music.length; i++) {
          music[i] = full[i] - voice[i];
        }
        String save(String name, Int16List d) {
          final path = p.join(dir.path, '$s$name.raw');
          File(path).writeAsBytesSync(d.buffer.asUint8List());
          return path;
        }

        final m = save('m', music);
        final drums = p.join(dir.path, '${s}d.raw');
        splitDrumsNow(musicPath: m, drumsPath: drums);
        sources.add(
          SongSources(
            full: save('f', full),
            fullRate: fusionRate,
            voice: save('v', voice),
            music: m,
            drums: drums,
          ),
        );
      }
      final a = arrangeFusion(songs, length: FusionLength.short, seed: 2);
      final out = p.join(dir.path, 'fusion.wav');
      final progress = <double>[];
      renderArrangementNow(
        arr: a,
        sources: sources,
        outPath: out,
        onProgress: progress.add,
      );
      expect(progress.last, 1);
      final bytes = File(out).readAsBytesSync();
      final pcm = Int16List.view(bytes.buffer, 44, (bytes.length - 44) ~/ 2);
      expect(pcm.length ~/ 2, closeTo(a.duration * fusionRate, 2));
      var peak = 0, silent = 0;
      for (var i = 0; i < pcm.length; i += 2) {
        peak = max(peak, pcm[i].abs());
      }
      // Seconds with no sound at all.
      for (var s = 0; s + fusionRate <= pcm.length ~/ 2; s += fusionRate) {
        var e = 0.0;
        for (var i = s; i < s + fusionRate; i++) {
          e += pcm[i * 2] * pcm[i * 2].toDouble();
        }
        if (e / fusionRate < 1) silent++;
      }
      expect(peak, lessThanOrEqualTo(32767 * 0.95));
      expect(peak, greaterThan(3000));
      expect(silent, 0);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  final songsEnv = Platform.environment['SONDA_FUSION_SONGS'];
  final model = modelFrom(Platform.environment['SONDA_SEPARATION_MODEL']);
  test(
    'real songs',
    () async {
      final paths = songsEnv!.split(';');
      final out = Platform.environment['SONDA_FUSION_OUT'] ?? '/tmp';
      final songs = <FusionSong>[];
      final sources = <SongSources>[];
      for (final path in paths) {
        final name = p.basenameWithoutExtension(path);
        final dir = Directory(p.join('/tmp/stems', name))
          ..createSync(recursive: true);
        final full = p.join(dir.path, 'cancion.raw');
        if (!File(full).existsSync()) {
          final r = await Process.run('ffmpeg', [
            '-v',
            'error',
            '-y',
            '-i',
            path,
            '-ac',
            '2',
            '-ar',
            '44100',
            '-f',
            's16le',
            full,
          ]);
          expect(r.exitCode, 0);
        }
        final voice = p.join(dir.path, 'voz.raw');
        final music = p.join(dir.path, 'musica.raw');
        final drums = p.join(dir.path, 'bateria.raw');
        StemStats? stats;
        if (!File(voice).existsSync() ||
            !File(p.join(dir.path, 'ok')).existsSync()) {
          stats = await separateSong(
            pcmPath: full,
            rate: 44100,
            model: model!,
            voicePath: voice,
            musicPath: music,
          );
          File(p.join(dir.path, 'ok')).writeAsStringSync('');
        }
        if (!File(drums).existsSync()) {
          splitDrumsNow(musicPath: music, drumsPath: drums);
        }
        final v = readRaw(voice);
        stats ??= stemStatsFor(v);
        // Like the app: four frames averaged, about 11 kHz.
        Float32List down(String path) {
          final d = readRaw(path);
          final out = Float32List(d.length ~/ 8);
          for (var i = 0; i < out.length; i++) {
            var acc = 0;
            for (var k = 0; k < 8; k++) {
              acc += d[i * 8 + k];
            }
            out[i] = acc / (8 * 32768);
          }
          return out;
        }

        final whole = down(full);
        final rhythm = analyzeRhythm(whole, 11025);
        final map = analyzeStructure(
          mono: down(music),
          rate: 11025,
          rhythm: rhythm,
          voice: stats,
          voiceMono: down(voice),
        );
        var e = 0.0;
        for (final x in whole) {
          e += x * x;
        }
        final loud = 10 * log(e / whole.length + 1e-12) / ln10;
        // ignore: avoid_print
        print(
          '$name: ${rhythm.bpm.toStringAsFixed(1)} bpm ${rhythm.keyName} '
          '${loud.toStringAsFixed(1)} dB\n  ${map.summary}',
        );
        songs.add(
          FusionSong(
            map: map,
            rhythm: rhythm,
            duration: v.length / 2 / 44100,
            loudDb: loud,
            stats: stats,
          ),
        );
        sources.add(
          SongSources(
            full: full,
            fullRate: 44100,
            voice: voice,
            music: music,
            drums: drums,
          ),
        );
      }
      for (var seed = 0; seed < 3; seed++) {
        final a = arrangeFusion(songs, seed: seed);
        checkPlan(a, songs);
        // ignore: avoid_print
        print(
          '--- versión $seed (${a.duration.toStringAsFixed(1)} s)\n${describe(a)}',
        );
        final sw = Stopwatch()..start();
        renderArrangementNow(
          arr: a,
          sources: sources,
          outPath: p.join(out, 'fusion_$seed.wav'),
        );
        // ignore: avoid_print
        print('mezclada en ${sw.elapsedMilliseconds} ms');
      }
    },
    skip: songsEnv == null ? 'SONDA_FUSION_SONGS no definido' : null,
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

/// Voice statistics from a voice part already on disk.
StemStats stemStatsFor(Int16List v) {
  final step = (stemStepSec * 44100).round();
  final n = v.length ~/ 2 ~/ step;
  final level = Float32List(n);
  for (var i = 0; i < n; i++) {
    var e = 0.0;
    for (var j = i * step; j < (i + 1) * step; j++) {
      final m = (v[j * 2] + v[j * 2 + 1]) / 65536;
      e += m * m;
    }
    level[i] = sqrt(e / step);
  }
  final sorted = Float32List.fromList(level)..sort();
  final p90 = sorted[(sorted.length * 0.9).floor()];
  return StemStats(
    frames: v.length ~/ 2,
    voiceLevel: level,
    voiceDb: 20 * log(p90 + 1e-9) / ln10,
    musicDb: -18,
  );
}
