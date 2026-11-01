import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/fusion/fusion_match.dart';
import '../services/fusion/fusion_plan.dart';
import '../services/fusion/fusion_session.dart';
import '../services/separation_service.dart';
import 'widgets/cover_art.dart';
import 'widgets/entrance.dart';

/// Opens the fusion screen, with [base] already chosen if given.
Future<void> openFusion(BuildContext context, {Song? base}) => Navigator.push(
  context,
  MaterialPageRoute(builder: (_) => FusionScreen(base: base)),
);

/// "Fusión": the music of one song with the voice of another. Both are
/// split into voice and music on the device; the voice is brought to the
/// music's tempo and key and its chorus lands on the music's. It can be
/// heard first and saved as a new song (with both videos mixed when they
/// have them).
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
  int _shift = 0;
  double _balance = 0.5;

  AudioPlayer? _player;
  StreamSubscription<PlayerState>? _playerSub;
  var _preview = _Preview.idle;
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
    if (!separation.ready) return;
    for (final t in [_ta, _tb]) {
      if (t != null && t.stems == null) _split(t);
    }
  }

  void _split(FusionTrack t) {
    if (!separation.ready) return;
    _session.split(t).then((_) => _changed(), onError: (Object _) {});
  }

  FusionPlan? get _plan {
    final a = _ta, b = _tb;
    if (a == null || b == null || a.stems == null || b.stems == null) {
      return null;
    }
    return _session.plan(a, b, shiftBars: _shift, balance: _balance);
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
      _shift = 0;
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
            if (t.stems == null) _split(t);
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
      _shift = 0;
    });
  }

  Future<void> _pick(int slot) async {
    final other = slot == 0 ? _b : _a;
    final s = await _pickSong(context, exclude: other);
    if (s != null && mounted) _choose(slot, s);
  }

  // ------------------------------------------------------------ preview

  void _stopPreview() {
    _previewToken++;
    _player?.stop();
    if (_preview != _Preview.idle && mounted) {
      setState(() => _preview = _Preview.idle);
    }
  }

  Future<void> _togglePreview() async {
    if (_preview != _Preview.idle) {
      _stopPreview();
      return;
    }
    final a = _ta, b = _tb, plan = _plan;
    if (a == null || b == null || plan == null) return;
    final token = ++_previewToken;
    setState(() => _preview = _Preview.mixing);
    try {
      final wav = await _session.preview(a, b, plan);
      if (!mounted || token != _previewToken) return;
      if (player.playing) await player.pause();
      final p = _player ??= AudioPlayer();
      _playerSub ??= p.playerStateStream.listen((st) {
        if (st.processingState == ProcessingState.completed && mounted) {
          setState(() => _preview = _Preview.idle);
        }
      });
      await p.setFilePath(wav);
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

  // --------------------------------------------------------------- save

  Future<void> _save() async {
    final a = _ta, b = _tb, plan = _plan;
    if (a == null || b == null || plan == null) return;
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
        plan,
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
      'base' =>
        'Este dispositivo no pudo mezclar los dos vídeos, así que '
            'lleva solo el de la base.',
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
    final plan = _plan;
    final match = plan == null
        ? null
        : describeMatch(
            _ta!.rhythm,
            _tb!.rhythm,
            plan,
            voice: _tb!.stems?.stats,
          );
    final colorA = _a == null ? scheme.primary : Color(_a!.themeColor);
    final colorB = _b == null ? scheme.tertiary : Color(_b!.themeColor);
    final ready = plan != null;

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
                      'La música de una canción con la voz de otra. Sonda '
                      'separa la voz y la música de cada una; la voz se '
                      'adapta al ritmo y al tono de la música y su '
                      'estribillo cae justo en el de la otra.',
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  if (!separation.ready) ...[
                    const SizedBox(height: 14),
                    const _ModelCard(),
                  ],
                  const SizedBox(height: 18),
                  Entrance(
                    index: 1,
                    child: _Slot(
                      label: 'MÚSICA',
                      icon: Icons.piano_rounded,
                      hint:
                          'Pone la música: se le quita la voz y marca el '
                          'ritmo y el tono',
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
                      label: 'VOZ',
                      icon: Icons.mic_rounded,
                      hint:
                          'Pone la voz: se adapta a la música y su '
                          'estribillo cae en el de ella',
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
                    child: match == null
                        ? const SizedBox.shrink()
                        : _MatchCard(
                            key: const ValueKey('match'),
                            match: match,
                          ),
                  ),
                  if (ready) ...[
                    const SizedBox(height: 14),
                    _Controls(
                      balance: _balance,
                      shift: _shift,
                      onBalance: (v) {
                        _stopPreview();
                        setState(() => _balance = v);
                      },
                      onShift: (v) {
                        _stopPreview();
                        setState(() => _shift = v);
                      },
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
                            _Preview.mixing => const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                              ),
                            ),
                            _Preview.playing => const Icon(Icons.stop_rounded),
                            _Preview.idle => const Icon(
                              Icons.headphones_rounded,
                            ),
                          },
                          label: Text(
                            _preview == _Preview.playing ? 'Parar' : 'Escuchar',
                          ),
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
                          ? 'El vídeo será una mezcla de los dos: el de la '
                                'voz se ve más mientras canta.'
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
      final splitDone = session.splitting[id];
      final failed = error ?? session.splitErrors[id];
      var busy = false;
      if (failed != null) {
        detail = failed;
      } else if (t == null) {
        detail = 'Escuchando su ritmo y su tono…';
        busy = true;
      } else if (splitDone != null) {
        detail = 'Separando la voz y la música… ${(splitDone * 100).round()} %';
        busy = true;
      } else if (session.splitWaiting.contains(id)) {
        detail = 'Esperando su turno para separar la voz…';
        busy = true;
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
          message: 'Cambiar cuál pone la voz',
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

class _MatchCard extends StatelessWidget {
  const _MatchCard({super.key, required this.match});
  final FusionMatch match;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final good = match.level >= 2;
    final accent = match.level == 0 ? scheme.error : scheme.primary;
    Widget row(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                good ? Icons.auto_awesome_rounded : Icons.tune_rounded,
                color: accent,
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(
                match.label,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: accent,
                ),
              ),
              const Spacer(),
              for (var i = 0; i < 3; i++)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Container(
                    width: 18,
                    height: 6,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(3),
                      color: i < match.level
                          ? accent
                          : scheme.onSurfaceVariant.withValues(alpha: 0.25),
                    ),
                  ),
                ),
            ],
          ),
          row(Icons.speed_rounded, match.tempo),
          row(Icons.music_note_rounded, match.key),
          for (final n in match.notes)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                n,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.balance,
    required this.shift,
    required this.onBalance,
    required this.onShift,
  });
  final double balance;
  final int shift;
  final ValueChanged<double> onBalance;
  final ValueChanged<int> onShift;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final small = theme.textTheme.labelMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final where = switch (shift) {
      0 => 'Estribillo con estribillo',
      1 => '1 compás después',
      -1 => '1 compás antes',
      > 0 => '$shift compases después',
      _ => '${-shift} compases antes',
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Volumen de la voz',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          Row(
            children: [
              Text('Más baja', style: small),
              Expanded(
                child: Slider(
                  value: balance,
                  min: 0.2,
                  max: 0.8,
                  divisions: 12,
                  onChanged: onBalance,
                ),
              ),
              Text('Más alta', style: small),
              const SizedBox(width: 8),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Dónde cae la voz',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          Row(
            children: [
              IconButton(
                tooltip: 'Un compás antes',
                onPressed: shift > -16 ? () => onShift(shift - 1) : null,
                icon: const Icon(Icons.remove_rounded),
              ),
              Expanded(
                child: Text(
                  where,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Un compás después',
                onPressed: shift < 16 ? () => onShift(shift + 1) : null,
                icon: const Icon(Icons.add_rounded),
              ),
            ],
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
                'Para quitarle la voz a una canción y sacar la de la otra, '
                'Sonda usa un modelo que se descarga una sola vez. Después '
                'todo funciona sin internet.',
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
