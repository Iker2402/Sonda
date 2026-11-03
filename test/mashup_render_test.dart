import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/fusion/mashup_analysis.dart';
import 'package:sonda/services/fusion/mashup_plan.dart';
import 'package:sonda/services/fusion/mashup_render.dart';
import 'package:sonda/services/fusion/stretch.dart';

/// Needs the parts of two real songs (SONDA_MASHUP_SONGS=dirA,dirB, each
/// with voz.raw, musica.raw and bateria.raw), the native library
/// (SONDA_DSP_LIB) and where to write (SONDA_MASHUP_OUT, a .wav).
void main() {
  final env = Platform.environment;
  final dirs = env['SONDA_MASHUP_SONGS']?.split(',');
  final out = env['SONDA_MASHUP_OUT'];
  final seed = int.tryParse(env['SONDA_MASHUP_SEED'] ?? '') ?? 0;
  test(
    'plans and mixes a mashup of two real songs',
    () async {
      final songs = [
        for (final d in dirs!)
          MashupSource(
            voicePath: '$d/voz.raw',
            musicPath: '$d/musica.raw',
            drumsPath: '$d/bateria.raw',
            map: analyzeMashup(
              voicePath: '$d/voz.raw',
              musicPath: '$d/musica.raw',
              drumsPath: '$d/bateria.raw',
            )!,
          ),
      ];
      final plan = planMashup(songs[0].map, songs[1].map, seed: seed);
      // ignore: avoid_print
      print(
        'tempo ${plan.tempo.toStringAsFixed(1)} (A ${songs[0].map.bpm.toStringAsFixed(1)}, '
        'B ${songs[1].map.bpm.toStringAsFixed(1)} x${plan.multB}), shifts '
        '${plan.shift}, keys ok ${plan.keyOk}, fit ${plan.keyFit.toStringAsFixed(2)}',
      );
      final starts = plan.starts;
      for (var i = 0; i < plan.slots.length; i++) {
        final s = plan.slots[i];
        // ignore: avoid_print
        print(
          '${starts[i].toStringAsFixed(1).padLeft(6)} s  ${slotName(s.kind).padRight(17)} '
          '${s.layers.map((k, v) => MapEntry(k.name, v))} '
          '${s.fit == null ? '' : 'fit ${s.fit!.toStringAsFixed(2)}'}',
        );
      }
      expect(stretchAvailable(), isTrue);
      final sw = Stopwatch()..start();
      final ok = await renderMashup(
        songs: songs,
        plan: plan,
        outPath: out!,
        busDir: '$out.buses',
      );
      // ignore: avoid_print
      print('mixed in ${sw.elapsedMilliseconds} ms');
      expect(ok, isTrue);
      expect(
        File(out).lengthSync(),
        greaterThan(44 + plan.totalBars * plan.barSec * 44100 * 4 * 0.9),
      );
    },
    timeout: const Timeout(Duration(minutes: 10)),
    skip: dirs == null || out == null
        ? 'needs SONDA_MASHUP_SONGS and SONDA_MASHUP_OUT'
        : false,
  );
}
