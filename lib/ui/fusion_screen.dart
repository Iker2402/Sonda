import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/fusion/fusion_session.dart';
import '../services/fusion/mashup_plan.dart';
import '../services/separation_service.dart';
import 'widgets/cover_art.dart';
import 'widgets/entrance.dart';

/// Opens the fusion screen, with [base] already chosen if given.
Future<void> openFusion(BuildContext context, {Song? base}) => Navigator.push(
  context,
  MaterialPageRoute(builder: (_) => FusionScreen(base: base)),
);

/// "Fusión": a studio mashup of two songs. Both are split on the device
/// (voice, drums, bass and chords), brought to one tempo and to keys that
/// go together, and rebuilt as a new song whose parts mix the layers of
/// both (one's voice over the other's music and beat), dressed with
/// effects. It can be heard first and saved as a new song (the video
/// follows whose voice is singing).
class FusionScreen extends StatefulWidget {
  const FusionScreen({super.key, this.base});
  final Song? base;

  @override
  State<FusionScreen> createState() => _FusionScreenState();
}

enum _Preview { idle, mixing, playing }

class _FusionScreenState extends State<FusionScreen> {
  late final FusionSession _session = FusionSession(library, separation)
    ..addListener(_changed);
  Song? _a, _b;
  FusionTrack? _ta, _tb;
  String? _errorA, _errorB;
  var _length = MashupLength.normal;
  int _seed = 0;

  MashupPlan? _arr;
  String? _arrKey;

  AudioPlayer? _player;
  StreamSubscription<PlayerState>? _playerSub;
  StreamSubscription<Duration>? _positionSub;
  var _preview = _Preview.idle;
  double _mixed = 0;
  double? _position;
  int _previewToken = 0;

  @override
  void initState() {
    super.initState();
    _session.cleanLeftovers();
    separation.addListener(_modelChanged);
    if (widget.base != null) _choose(0, widget.base!);
  }

  @override
  void dispose() {
    separation.removeListener(_modelChanged);
    _session.removeListener(_changed);
    _playerSub?.cancel();
    _positionSub?.cancel();
    _player?.dispose();
    _session.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The model was downloaded (or changed): split what is chosen.
  void _modelChanged() {
    if (!mounted) return;
    setState(() {});
    for (final t in [_ta, _tb]) {
      if (t != null) _session.useCurrentModel(t);
    }
    if (!separation.ready) return;
    for (final t in [_ta, _tb]) {
      if (t != null && !t.ready) _split(t);
    }
  }

  void _split(FusionTrack t) {
    if (!separation.ready) return;
    _session.split(t).then((_) => _changed(), onError: (Object _) {});
  }

  /// The plan for what is chosen (made again only when something changed).
  MashupPlan? get _plan {
    final a = _ta, b = _tb;
    if (a == null || b == null || !a.ready || !b.ready) return null;
    final key =
        '${a.song.id}|${b.song.id}|${_length.name}|$_seed|'
        '${a.stems!.voicePath}|${b.stems!.voicePath}';
    if (key != _arrKey) {
      _arrKey = key;
      try {
        _arr = _session.plan(a, b, length: _length, seed: _seed);
      } catch (e) {
        debugPrint('Mashup plan failed: $e');
        _arr = null;
      }
    }
    return _arr;
  }

  void _choose(int slot, Song s) {
    _stopPreview();
    setState(() {
      if (slot == 0) {
        _a = s;
        _ta = null;
        _errorA = null;
      } else {
        _b = s;
        _tb = null;
        _errorB = null;
      }
      _seed = 0;
    });
    _session
        .track(s)
        .then(
          (t) {
            if (!mounted) return;
            setState(() {
              if (slot == 0 && _a?.id == s.id) _ta = t;
              if (slot == 1 && _b?.id == s.id) _tb = t;
            });
            if (!t.ready) _split(t);
          },
          onError: (Object e) {
            if (!mounted) return;
            setState(() {
              const msg = 'No se pudo leer esta canción';
              if (slot == 0 && _a?.id == s.id) _errorA = msg;
              if (slot == 1 && _b?.id == s.id) _errorB = msg;
            });
          },
        );
  }

  void _swap() {
    _stopPreview();
    setState(() {
      final a = _a, ta = _ta, ea = _errorA;
      _a = _b;
      _ta = _tb;
      _errorA = _errorB;
      _b = a;
      _tb = ta;
      _errorB = ea;
      _seed = 0;
    });
  }

  Future<void> _pick(int slot) async {
    final other = slot == 0 ? _b : _a;
    final s = await _pickSong(context, exclude: other);
    if (s != null && mounted) _choose(slot, s);
  }

  /// Another version: the next seed whose plan is not the same as this one.
  void _another() {
    final now = _plan;
    _stopPreview();
    String sig(MashupPlan x) => [
      for (final s in x.slots)
        '${s.kind.name}${s.layers.entries.map((e) => '${e.key.name}${e.value}').join()}',
    ].join('|');
    final was = now == null ? null : sig(now);
    for (var i = 0; i < 8; i++) {
      _seed++;
      final next = _plan;
      if (next == null || was == null || sig(next) != was) break;
    }
    setState(() {});
  }

  // ------------------------------------------------------------ preview

  void _stopPreview() {
    _previewToken++;
    _player?.stop();
    if (_preview != _Preview.idle || _position != null) {
      if (mounted) {
        setState(() {
          _preview = _Preview.idle;
          _position = null;
        });
      }
    }
  }

  /// Mixes the whole result (once per plan) and plays it from [from].
  Future<void> _play({double from = 0}) async {
    final a = _ta, b = _tb, arr = _plan;
    if (a == null || b == null || arr == null) return;
    final token = ++_previewToken;
    setState(() {
      _preview = _Preview.mixing;
      _mixed = 0;
    });
    try {
      final wav = await _session.preview(
        a,
        b,
        arr,
        onProgress: (d) {
          if (mounted && token == _previewToken) setState(() => _mixed = d);
        },
      );
      if (!mounted || token != _previewToken) return;
      if (player.playing) await player.pause();
      final p = _player ??= AudioPlayer();
      _playerSub ??= p.playerStateStream.listen((st) {
        if (st.processingState == ProcessingState.completed && mounted) {
          setState(() {
            _preview = _Preview.idle;
            _position = null;
          });
        }
      });
      _positionSub ??= p.positionStream.listen((d) {
        if (mounted && _preview == _Preview.playing) {
          setState(() => _position = d.inMilliseconds / 1000);
        }
      });
      await p.setFilePath(wav);
      if (from > 0) await p.seek(Duration(milliseconds: (from * 1000).round()));
      if (!mounted || token != _previewToken) return;
      setState(() => _preview = _Preview.playing);
      await p.play();
    } catch (e) {
      debugPrint('Fusion preview failed: $e');
      if (!mounted) return;
      setState(() => _preview = _Preview.idle);
      _toast('No se pudo preparar la escucha');
    }
  }

  Future<void> _togglePreview() async {
    if (_preview != _Preview.idle) {
      _stopPreview();
      return;
    }
    await _play();
  }

  /// Plays from [sec] (mixing first if needed).
  Future<void> _seek(double sec) async {
    final p = _player;
    if (_preview == _Preview.playing && p != null) {
      await p.seek(Duration(milliseconds: (sec * 1000).round()));
      return;
    }
    if (_preview == _Preview.mixing) return;
    await _play(from: sec);
  }

  // --------------------------------------------------------------- save

  Future<void> _save() async {
    final a = _ta, b = _tb, arr = _plan;
    if (a == null || b == null || arr == null) return;
    _stopPreview();
    final progress = ValueNotifier<(double, String)>((0, 'Preparando'));
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          _SavingDialog(progress: progress, onCancel: _session.cancel),
    );
    ({Song song, String level})? result;
    Object? error;
    try {
      result = await _session.save(
        a,
        b,
        arr,
        onProgress: (d, what) => progress.value = (d, what),
      );
    } catch (e) {
      debugPrint('Fusion save failed: $e');
      error = e;
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    await dialog;
    progress.dispose();
    if (!mounted) return;
    if (result == null) {
      if (error is! FusionCancelled) {
        _toast('No se pudo guardar la fusión');
      }
      return;
    }
    await _showDone(result.song, result.level);
  }

  Future<void> _showDone(Song song, String level) async {
    final note = switch (level) {
      'audio' when (_a?.isVideo ?? false) || (_b?.isVideo ?? false) =>
        'Este dispositivo no pudo crear el vídeo, así que se ha guardado '
            'solo el sonido.',
      _ => null,
    };
    final play = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        icon: const Icon(Icons.auto_awesome_rounded),
        title: const Text('¡Fusión lista!'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CoverArt(song: song, size: 64, radius: 14),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        song.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Guardada en tu música, en el álbum «Fusiones»',
                        style: Theme.of(d).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (note != null) ...[
              const SizedBox(height: 14),
              Text(note, style: Theme.of(d).textTheme.bodySmall),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('Hacer otra'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(d, true),
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('Escuchar'),
          ),
        ],
      ),
    );
    if (play == true && mounted) {
      await player.playSongs([song]);
      if (mounted) Navigator.pop(context);
    }
  }

  void _toast(String msg) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final arr = _plan;
    final colorA = _a == null ? scheme.primary : Color(_a!.themeColor);
    final colorB = _b == null ? scheme.tertiary : Color(_b!.themeColor);
    final ready = arr != null;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('Fusión'),
      ),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.lerp(scheme.surface, colorA, 0.22)!,
              scheme.surface,
              Color.lerp(scheme.surface, colorB, 0.22)!,
            ],
            stops: const [0, 0.5, 1],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
                children: [
                  Entrance(
                    index: 0,
                    child: Text(
                      'Un mashup de estudio: Sonda separa la voz, la batería '
                      'y la música de las dos canciones, las lleva al mismo '
                      'tempo y a tonos que encajan, y monta una canción '
                      'nueva cruzándolas: la voz de una sobre la música y '
                      'la batería de la otra, con intro, subidas y un '
                      'estribillo final con las dos voces.',
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  if (!separation.ready) ...[
                    const SizedBox(height: 14),
                    const _ModelCard(),
                  ] else if (!separation.model.demucs &&
                      SeparationService.models.any((m) => m.demucs)) ...[
                    const SizedBox(height: 14),
                    const _StudioHint(),
                  ],
                  const SizedBox(height: 18),
                  Entrance(
                    index: 1,
                    child: _Slot(
                      label: 'CANCIÓN 1',
                      icon: Icons.looks_one_rounded,
                      hint: 'La que empieza',
                      song: _a,
                      track: _ta,
                      error: _errorA,
                      session: _session,
                      color: colorA,
                      onTap: () => _pick(0),
                    ),
                  ),
                  _SwapButton(
                    enabled: _a != null || _b != null,
                    colorA: colorA,
                    colorB: colorB,
                    onTap: _swap,
                  ),
                  Entrance(
                    index: 2,
                    child: _Slot(
                      label: 'CANCIÓN 2',
                      icon: Icons.looks_two_rounded,
                      hint: 'La que le responde',
                      song: _b,
                      track: _tb,
                      error: _errorB,
                      session: _session,
                      color: colorB,
                      onTap: () => _pick(1),
                    ),
                  ),
                  const SizedBox(height: 18),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    child: arr == null
                        ? const SizedBox.shrink()
                        : _TimelineCard(
                            key: ValueKey(_arrKey),
                            plan: arr,
                            songs: [_a!, _b!],
                            colors: [colorA, colorB],
                            position: _position,
                            onSeek: _seek,
                          ),
                  ),
                  if (ready) ...[
                    const SizedBox(height: 14),
                    _Controls(
                      length: _length,
                      onLength: (v) {
                        _stopPreview();
                        setState(() => _length = v);
                      },
                      onAnother: _another,
                    ),
                  ],
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(52),
                          ),
                          onPressed: ready ? _togglePreview : null,
                          icon: switch (_preview) {
                            _Preview.mixing => SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                value: _mixed > 0.02 ? _mixed : null,
                              ),
                            ),
                            _Preview.playing => const Icon(Icons.stop_rounded),
                            _Preview.idle => const Icon(
                              Icons.headphones_rounded,
                            ),
                          },
                          label: Text(switch (_preview) {
                            _Preview.mixing => 'Mezclando',
                            _Preview.playing => 'Parar',
                            _Preview.idle => 'Escuchar',
                          }),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: _GlowButton(
                          enabled: ready,
                          colorA: colorA,
                          colorB: colorB,
                          label: 'Guardar como canción nueva',
                          onTap: _save,
                        ),
                      ),
                    ],
                  ),
                  if (ready) ...[
                    const SizedBox(height: 10),
                    Text(
                      _a!.isVideo || _b!.isVideo
                          ? 'El vídeo va siguiendo a la canción que suena en '
                                'cada parte.'
                          : 'Se guarda con una portada hecha con las dos.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Slot extends StatelessWidget {
  const _Slot({
    required this.label,
    required this.icon,
    required this.hint,
    required this.song,
    required this.track,
    required this.error,
    required this.session,
    required this.color,
    required this.onTap,
  });

  final String label, hint;
  final IconData icon;
  final Song? song;
  final FusionTrack? track;
  final String? error;
  final FusionSession session;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final s = song;
    final radius = BorderRadius.circular(24);
    Widget info;
    if (s == null) {
      info = Text(
        'Elegir canción',
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w800,
        ),
      );
    } else {
      final t = track;
      final String detail;
      final id = s.id;
      final done = session.splitting[id];
      final failed = error ?? session.splitErrors[id];
      var busy = false;
      if (failed != null) {
        detail = failed;
      } else if (t == null) {
        detail = 'Escuchando su ritmo y su tono…';
        busy = true;
      } else if (done != null) {
        final stage = session.splitStage[id] ?? 'Preparando';
        detail = '$stage… ${(done * 100).round()} %';
        busy = true;
      } else if (session.splitWaiting.contains(id)) {
        detail = 'Esperando su turno…';
        busy = true;
      } else if (t.ready) {
        final map = t.mashup!;
        final sung = map.sung.where((v) => v).length;
        detail =
            '${map.bpm.round()} BPM · ${map.keyName} · ${map.barCount} '
            'compases${sung < 8 ? ' · instrumental' : ''}';
      } else {
        detail = '${t.rhythm.bpm.round()} BPM · ${t.rhythm.keyName}';
      }
      info = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            s.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            s.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (busy) ...[
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: color,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: failed != null ? scheme.error : color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    }
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: color.withValues(alpha: 0.45), width: 1.2),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(alpha: 0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: s == null
                    ? Container(
                        width: 76,
                        height: 76,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          color: color.withValues(alpha: 0.18),
                        ),
                        child: Icon(Icons.add_rounded, color: color, size: 32),
                      )
                    : CoverArt(song: s, size: 76, radius: 16),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(icon, size: 14, color: color),
                        const SizedBox(width: 5),
                        Text(
                          label,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: color,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.6,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    info,
                    if (s == null) ...[
                      const SizedBox(height: 2),
                      Text(
                        hint,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

class _SwapButton extends StatelessWidget {
  const _SwapButton({
    required this.enabled,
    required this.colorA,
    required this.colorB,
    required this.onTap,
  });
  final bool enabled;
  final Color colorA, colorB;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: Tooltip(
          message: 'Cambiar cuál empieza',
          child: Material(
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: Ink(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [colorA, colorB],
                ),
              ),
              child: InkWell(
                onTap: enabled ? onTap : null,
                child: const SizedBox(
                  width: 46,
                  height: 46,
                  child: Icon(
                    Icons.swap_vert_rounded,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _clock(double sec) {
  final s = sec.round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// The effect that dresses a part, for its chip.
(String, IconData)? _effect(MashupSlot s) {
  if (s.answer) return ('Dúo', Icons.forum_rounded);
  if (s.riser) return ('Subida', Icons.trending_up_rounded);
  if (s.introSweep) return ('Filtro', Icons.graphic_eq_rounded);
  if (s.fade) return ('Eco final', Icons.blur_on_rounded);
  if (s.build) return ('Parón', Icons.pause_circle_outline_rounded);
  if (s.impact) return ('Golpe', Icons.bolt_rounded);
  return null;
}

/// Colours of a part: the singer's (or the music's) and, when it mixes
/// both songs, the other's too.
List<Color> _slotColors(MashupSlot s, List<Color> colors) {
  final main = s.voice == 2 ? 0 : (s.voice >= 0 ? s.voice : s.music);
  final mixed = s.voice == 2 || s.layers.values.any((l) => l.song != main);
  return mixed ? [colors[main], colors[1 - main]] : [colors[main]];
}

BoxDecoration _slotPaint(List<Color> c, BorderRadius r) => BoxDecoration(
  borderRadius: r,
  color: c.length == 1 ? c.first : null,
  gradient: c.length > 1 ? LinearGradient(colors: c) : null,
);

/// The result, part by part: a bar with every part in its songs' colours
/// (tap to listen from there), and the list of parts with whose voice,
/// music and drums each has.
class _TimelineCard extends StatelessWidget {
  const _TimelineCard({
    super.key,
    required this.plan,
    required this.songs,
    required this.colors,
    required this.position,
    required this.onSeek,
  });

  final MashupPlan plan;
  final List<Song> songs;
  final List<Color> colors;
  final double? position;
  final ValueChanged<double> onSeek;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final total = plan.duration;
    final starts = plan.starts;
    final now = position;
    int? playing;
    if (now != null) {
      for (var i = 0; i < starts.length; i++) {
        if (now >= starts[i] - 0.05) playing = i;
      }
    }
    final titles = [for (final s in songs) s.title];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded, color: scheme.primary, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Tu mashup · ${_clock(total)}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Tooltip(
                message: plan.shift.any((v) => v != 0)
                    ? 'Las dos al mismo tempo y con el tono ajustado para que '
                          'encajen'
                    : 'Las dos al mismo tempo',
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(colors: colors),
                  ),
                  child: Text(
                    '${plan.tempo.round()} BPM',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, box) {
              final w = box.maxWidth;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) =>
                    onSeek((d.localPosition.dx / w).clamp(0.0, 1.0) * total),
                child: SizedBox(
                  height: 34,
                  child: Stack(
                    children: [
                      for (var i = 0; i < plan.slots.length; i++)
                        Positioned(
                          left: starts[i] / total * w,
                          width:
                              (plan.slots[i].bars * plan.barSec / total * w - 2)
                                  .clamp(1.0, w),
                          top: 0,
                          bottom: 0,
                          child: DecoratedBox(
                            decoration: _slotPaint(
                              _slotColors(plan.slots[i], colors),
                              BorderRadius.circular(6),
                            ),
                          ),
                        ),
                      if (now != null)
                        Positioned(
                          left: (now / total * w).clamp(0.0, w - 3),
                          top: 0,
                          bottom: 0,
                          width: 3,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: scheme.onSurface,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < plan.slots.length; i++)
            _SlotRow(
              slot: plan.slots[i],
              start: starts[i],
              titles: titles,
              colors: colors,
              playing: playing == i,
              onTap: () => onSeek(starts[i]),
            ),
        ],
      ),
    );
  }
}

class _SlotRow extends StatelessWidget {
  const _SlotRow({
    required this.slot,
    required this.start,
    required this.titles,
    required this.colors,
    required this.playing,
    required this.onTap,
  });

  final MashupSlot slot;
  final double start;
  final List<String> titles;
  final List<Color> colors;
  final bool playing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fx = _effect(slot);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 40,
              child: Text(
                _clock(start),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Container(
                width: 10,
                height: 10,
                decoration: _slotPaint(
                  _slotColors(slot, colors),
                  BorderRadius.circular(5),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Tooltip(
                message: slotLayers(slot, titles),
                waitDuration: const Duration(milliseconds: 600),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      slotName(slot.kind),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: playing ? scheme.primary : null,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: [
                        if (slot.voice == 2)
                          _LayerChip(
                            label: 'Voces',
                            songs: const [0, 1],
                            colors: colors,
                          )
                        else if (slot.voice >= 0)
                          _LayerChip(
                            label: 'Voz',
                            songs: [slot.voice],
                            colors: colors,
                          ),
                        _LayerChip(
                          label: 'Música',
                          songs: [slot.music],
                          colors: colors,
                        ),
                        _LayerChip(
                          label: 'Batería',
                          songs: [slot.drums],
                          colors: colors,
                        ),
                        if (fx != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              color: scheme.secondaryContainer,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  fx.$2,
                                  size: 13,
                                  color: scheme.onSecondaryContainer,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  fx.$1,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSecondaryContainer,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One layer of a part (voice, music or drums), tinted with the colour of
/// the song it comes from and numbered like the song cards, so it reads
/// without colour too.
class _LayerChip extends StatelessWidget {
  const _LayerChip({
    required this.label,
    required this.songs,
    required this.colors,
  });

  final String label;
  final List<int> songs;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tint = [for (final s in songs) colors[s]];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        gradient: LinearGradient(
          colors: [
            for (final c in tint.length == 1 ? [tint[0], tint[0]] : tint)
              c.withValues(alpha: 0.22),
          ],
        ),
        border: Border.all(color: tint.first.withValues(alpha: 0.55)),
      ),
      child: Text(
        '$label ${songs.map((s) => s + 1).join('+')}',
        style: theme.textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.onSurface,
        ),
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.length,
    required this.onLength,
    required this.onAnother,
  });
  final MashupLength length;
  final ValueChanged<MashupLength> onLength;
  final VoidCallback onAnother;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final title = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w700,
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Duración', style: title),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<MashupLength>(
              segments: const [
                ButtonSegment(value: MashupLength.short, label: Text('Corta')),
                ButtonSegment(
                  value: MashupLength.normal,
                  label: Text('Normal'),
                ),
                ButtonSegment(value: MashupLength.long, label: Text('Larga')),
              ],
              selected: {length},
              showSelectedIcon: false,
              onSelectionChanged: (v) => onLength(v.first),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: onAnother,
              icon: const Icon(Icons.shuffle_rounded),
              label: const Text('Otra versión'),
            ),
          ),
        ],
      ),
    );
  }
}

class _GlowButton extends StatelessWidget {
  const _GlowButton({
    required this.enabled,
    required this.colorA,
    required this.colorB,
    required this.label,
    required this.onTap,
  });
  final bool enabled;
  final Color colorA, colorB;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(26);
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: enabled ? 1 : 0.45,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            colors: [
              Color.lerp(colorA, scheme.primary, 0.35)!,
              Color.lerp(colorB, scheme.tertiary, 0.35)!,
            ],
          ),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: Color.lerp(
                      colorA,
                      colorB,
                      0.5,
                    )!.withValues(alpha: 0.4),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            onTap: enabled ? onTap : null,
            child: SizedBox(
              height: 52,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.auto_awesome_rounded,
                        color: Colors.white,
                        size: 19,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SavingDialog extends StatefulWidget {
  const _SavingDialog({required this.progress, required this.onCancel});
  final ValueNotifier<(double, String)> progress;
  final VoidCallback onCancel;

  @override
  State<_SavingDialog> createState() => _SavingDialogState();
}

class _SavingDialogState extends State<_SavingDialog> {
  var _cancelling = false;

  @override
  Widget build(BuildContext context) {
    final progress = widget.progress;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        actions: [
          TextButton(
            onPressed: _cancelling
                ? null
                : () {
                    setState(() => _cancelling = true);
                    widget.onCancel();
                  },
            child: Text(_cancelling ? 'Cancelando…' : 'Cancelar'),
          ),
        ],
        title: const Text('Creando la fusión'),
        content: ValueListenableBuilder<(double, String)>(
          valueListenable: progress,
          builder: (context, v, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(v.$2),
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: v.$1 <= 0 ? null : v.$1,
                  minHeight: 6,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '${(v.$1 * 100).round()} %',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A list of the library to choose one song from.
Future<Song?> _pickSong(BuildContext context, {Song? exclude}) {
  return showModalBottomSheet<Song>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _SongPicker(exclude: exclude),
  );
}

class _SongPicker extends StatefulWidget {
  const _SongPicker({this.exclude});
  final Song? exclude;

  @override
  State<_SongPicker> createState() => _SongPickerState();
}

class _SongPickerState extends State<_SongPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final songs =
        (_query.trim().isEmpty
                ? library.sorted(library.allSongs)
                : library.search(_query))
            .where((s) => s.id != widget.exclude?.id)
            .toList();
    final height = MediaQuery.sizeOf(context).height * 0.8;
    return SizedBox(
      height: height,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              autofocus: false,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: 'Buscar canción',
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: songs.isEmpty
                ? const Center(child: Text('Nada por aquí'))
                : ListView.builder(
                    itemCount: songs.length,
                    itemBuilder: (context, i) {
                      final s = songs[i];
                      return ListTile(
                        leading: CoverArt(song: s, size: 46, radius: 10),
                        title: Text(
                          s.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          s.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: s.isVideo
                            ? const Icon(Icons.movie_outlined, size: 18)
                            : null,
                        onTap: () => Navigator.pop(context, s),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Shown until the voice/music separator is ready: why it is needed, which
/// one, and the button to download it (once).
/// The quick separator is in use where the studio one could run: it
/// offers the change (the studio one is what makes the mashup clean).
class _StudioHint extends StatelessWidget {
  const _StudioHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final studio = SeparationService.models.firstWhere((m) => m.demucs);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.tune_rounded, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Con el separador ${studio.label} (${studio.sizeMb} MB) la voz, '
              'la batería y la música salen mucho más limpias y el mashup '
              'suena de estudio.',
              style: theme.textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            onPressed: () => settings.separationModel = studio.id,
            child: const Text('Usarlo'),
          ),
        ],
      ),
    );
  }
}

class _ModelCard extends StatelessWidget {
  const _ModelCard();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([separation, settings]),
      builder: (context, _) {
        final Widget body;
        if (!separation.available) {
          body = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, color: scheme.error),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Este dispositivo no puede separar la voz de la música, '
                  'así que aquí no se pueden hacer fusiones. Hace falta un '
                  'móvil de 64 bits (casi todos los de los últimos años) o '
                  'el PC.',
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          );
        } else {
          final model = separation.model;
          final downloading = separation.downloadingId != null;
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.graphic_eq_rounded, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Falta el separador de voz',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Para separar la voz, la música y la batería de cada '
                'canción, Sonda usa un modelo que se descarga una sola vez. '
                'Después todo funciona sin internet.',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              if (SeparationService.models.length > 1)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in SeparationService.models)
                      ChoiceChip(
                        label: Text(
                          '${m.label} · ${m.sizeMb} MB'
                          '${separation.installed(m) ? ' ✓' : ''}',
                        ),
                        selected: model.id == m.id,
                        onSelected: downloading
                            ? null
                            : (_) => settings.separationModel = m.id,
                      ),
                  ],
                ),
              const SizedBox(height: 8),
              Text(
                '${model.description}.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              if (downloading) ...[
                Text(
                  separation.unpacking
                      ? 'Preparando el modelo…'
                      : 'Descargando… ${((separation.downloadProgress ?? 0) * 100).round()} %',
                  style: theme.textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: separation.unpacking
                        ? null
                        : separation.downloadProgress,
                    minHeight: 6,
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: separation.unpacking
                        ? null
                        : separation.cancelDownload,
                    child: const Text('Cancelar'),
                  ),
                ),
              ] else ...[
                FilledButton.icon(
                  onPressed: () => separation.download(model),
                  icon: const Icon(Icons.download_rounded),
                  label: Text('Descargar (${model.sizeMb} MB)'),
                ),
                if (separation.downloadError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    separation.downloadError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ],
              ],
            ],
          );
        }
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
          ),
          child: body,
        );
      },
    );
  }
}
