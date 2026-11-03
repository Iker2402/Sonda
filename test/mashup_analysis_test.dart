import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/fusion/mashup_analysis.dart';
import 'package:sonda/services/fusion/rhythm.dart';

/// Needs parts of real songs: SONDA_MASHUP_SONGS=dir1,dir2 (each with
/// voz.raw, musica.raw and bateria.raw).
void main() {
  final dirs = Platform.environment['SONDA_MASHUP_SONGS'];
  // ignore: avoid_print
  mashupLog = print;
  test('analyses the bars and key of real songs', () {
    for (final d in dirs!.split(',')) {
      final sw = Stopwatch()..start();
      final m = analyzeMashup(
        voicePath: '$d/voz.raw',
        musicPath: '$d/musica.raw',
        drumsPath: '$d/bateria.raw',
      );
      if (m == null) {
        // ignore: avoid_print
        print('$d: too short');
        continue;
      }
      final sung = m.sung.where((s) => s).length;
      // ignore: avoid_print
      print(
        '$d: ${m.bpm.toStringAsFixed(2)} bpm, ${m.barCount} bars from '
        '${m.bars.first.toStringAsFixed(3)} s, steady ${m.steady}, key '
        '${RhythmInfo.noteNames[m.tonic]} ${m.major ? 'maj' : 'min'} '
        '(${m.keyStrength.toStringAsFixed(2)}), sung $sung, '
        '${sw.elapsedMilliseconds} ms',
      );
      File('$d/mashup.json').writeAsStringSync(jsonEncode(m.toJson()));
      expect(m.barCount, greaterThan(4));
      final back = MashupMap.fromJson(
        jsonDecode(jsonEncode(m.toJson())) as Map<String, dynamic>,
      );
      expect(back.barCount, m.barCount);
    }
  }, skip: dirs == null ? 'needs SONDA_MASHUP_SONGS' : false);
}
