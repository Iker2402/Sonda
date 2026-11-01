import 'fusion_plan.dart';
import 'rhythm.dart';
import 'stem_stats.dart';

/// How well two songs go together, in words, for the fusion screen.
class FusionMatch {
  const FusionMatch({
    required this.level,
    required this.label,
    required this.tempo,
    required this.key,
    this.notes = const [],
  });

  /// 3: great, 2: very good, 1: good, 0: may sound forced.
  final int level;
  final String label;

  /// "124 → 128 BPM (+3 %)".
  final String tempo;

  /// "Re mayor → Do mayor (−2 semitonos)".
  final String key;

  /// Things worth knowing, if any.
  final List<String> notes;
}

/// The second song's key after the fusion moves it [semitones].
int shiftedKey(int key, int semitones) =>
    (key % 12 + semitones % 12 + 12) % 12 + (key >= 12 ? 12 : 0);

String _keyName(int key) => RhythmInfo(bpm: 120, beatSec: 0, key: key).keyName;

String _signed(num v) => v > 0 ? '+$v' : '−${v.abs()}';

/// How well the voice of [b] goes over the music of [a]. [voice] (the
/// voice part of [b]) tells if there is much voice at all.
FusionMatch describeMatch(
  RhythmInfo a,
  RhythmInfo b,
  FusionPlan plan, {
  StemStats? voice,
}) {
  final pct = ((plan.speedB - 1) * 100).round();
  final bpmB = b.bpm * plan.foldB;
  final tempo = pct == 0
      ? '${plan.bpm.round()} BPM las dos'
      : '${bpmB.round()} → ${plan.bpm.round()} BPM (${_signed(pct)} %)';

  final keyClear = a.keyStrength > 0.02 && b.keyStrength > 0.02;
  final newKey = shiftedKey(b.key, plan.semitonesB);
  final s = plan.semitonesB;
  final key = s == 0
      ? '${_keyName(b.key)} con ${_keyName(a.key)}'
      : '${_keyName(b.key)} → ${_keyName(newKey)} '
            '(${_signed(s)} semitono${s.abs() == 1 ? '' : 's'})';

  final notes = <String>[];
  if (plan.tempoWarning) {
    notes.add('Sus ritmos están lejos: la voz se nota más rápida o más lenta.');
  }
  if (plan.keyWarning) {
    notes.add('Sus tonos no casan del todo: puede chocar en algún momento.');
  }
  if (!keyClear) {
    notes.add('Una de las dos no tiene un tono claro; se deja como está.');
  }
  if (a.beatStrength < 0.12 || b.beatStrength < 0.12) {
    notes.add('Una de las dos casi no tiene ritmo marcado: escúchala antes.');
  }
  if (voice != null && voice.littleVoice) {
    notes.add(
      'En la canción de la voz casi no se ha encontrado voz: puede que sea '
      'instrumental.',
    );
  }

  final dist = keyClear ? keyDistance(a.key, newKey) : 0;
  final speedOff = (plan.speedB - 1).abs();
  final int level;
  if (plan.tempoWarning || plan.keyWarning) {
    level = 0;
  } else if (speedOff <= 0.04 && dist == 0) {
    level = 3;
  } else if (speedOff <= 0.08 && dist <= 1) {
    level = 2;
  } else {
    level = 1;
  }
  const labels = [
    'Puede sonar forzado',
    'Encajan bien',
    'Encajan muy bien',
    'Encajan de lujo',
  ];
  return FusionMatch(
    level: level,
    label: labels[level],
    tempo: tempo,
    key: key,
    notes: notes,
  );
}
