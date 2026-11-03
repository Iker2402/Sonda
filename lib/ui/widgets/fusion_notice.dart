import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../services/fusion/fusion_jobs.dart';
import '../fusion_screen.dart';
import 'cover_art.dart';

/// Over the whole app, for the fusion made in the background:
///  - while it is being saved and the fusion screen is closed, a small
///    pill with how it goes (tapping it goes back to the screen);
///  - when it ends, a card that lights up for a few seconds with the new
///    song and «Escuchar» (or that it could not be made).
///
/// It sits above the Navigator (MaterialApp.builder), so it uses
/// [navigatorKey] to open pages and shows no tooltips (there is no Overlay
/// up here).
class FusionNotice extends StatefulWidget {
  const FusionNotice({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  State<FusionNotice> createState() => _FusionNoticeState();
}

class _FusionNoticeState extends State<FusionNotice>
    with SingleTickerProviderStateMixin {
  late final AnimationController _glow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  FusionSaveJob? _done;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    fusionJobs.addListener(_changed);
    fusionJobs.finished.addListener(_finished);
  }

  @override
  void dispose() {
    fusionJobs.removeListener(_changed);
    fusionJobs.finished.removeListener(_finished);
    _hide?.cancel();
    _glow.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _finished() {
    final j = fusionJobs.finished.value;
    if (j == null || !mounted) return;
    setState(() => _done = j);
    _hide?.cancel();
    _hide = Timer(Duration(seconds: j.failed ? 7 : 10), _dismiss);
    // Three soft pulses of light, then it stays lit.
    _glow
      ..reset()
      ..repeat(reverse: true, count: 3);
  }

  void _dismiss() {
    _hide?.cancel();
    if (mounted) setState(() => _done = null);
    fusionJobs.finished.value = null;
  }

  Future<void> _listen(FusionSaveJob j) async {
    final song = j.result;
    _dismiss();
    if (song != null) await player.playSongs([song]);
  }

  void _openScreen() {
    widget.navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => const FusionScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final done = _done;
    final job = fusionJobs.job;
    Widget content;
    if (done != null) {
      content = _DoneCard(
        key: ValueKey(done),
        job: done,
        glow: _glow,
        onListen: () => _listen(done),
        onClose: _dismiss,
      );
    } else if (job != null && !fusionJobs.screenOpen) {
      content = _ProgressPill(
        key: const ValueKey('progress'),
        job: job,
        onTap: _openScreen,
      );
    } else {
      content = const SizedBox.shrink(key: ValueKey('none'));
    }
    return Stack(
      children: [
        widget.child,
        Positioned(
          top: top + 10,
          left: 12,
          right: 12,
          child: Align(
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 350),
              switchInCurve: Curves.easeOutBack,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, a) => FadeTransition(
                opacity: a,
                child: SlideTransition(
                  position: Tween(
                    begin: const Offset(0, -0.6),
                    end: Offset.zero,
                  ).animate(a),
                  child: child,
                ),
              ),
              child: content,
            ),
          ),
        ),
      ],
    );
  }
}

/// The two songs' colours, for the border and the light.
List<Color> _colors(FusionSaveJob j) => [
  Color(j.a.themeColor),
  Color(j.b.themeColor),
];

class _ProgressPill extends StatelessWidget {
  const _ProgressPill({super.key, required this.job, required this.onTap});
  final FusionSaveJob job;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = _colors(job);
    final radius = BorderRadius.circular(22);
    return Semantics(
      button: true,
      label: 'Creando la fusión, ${(job.progress * 100).round()} %',
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(colors: colors),
          boxShadow: [
            BoxShadow(
              color: Color.lerp(
                colors[0],
                colors[1],
                0.5,
              )!.withValues(alpha: 0.35),
              blurRadius: 14,
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(1.5),
          child: Material(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.94),
            borderRadius: radius,
            child: InkWell(
              borderRadius: radius,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        value: job.progress > 0.02 ? job.progress : null,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Creando la fusión · ${(job.progress * 100).round()} %',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DoneCard extends StatelessWidget {
  const _DoneCard({
    super.key,
    required this.job,
    required this.glow,
    required this.onListen,
    required this.onClose,
  });
  final FusionSaveJob job;
  final Animation<double> glow;
  final VoidCallback onListen;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = _colors(job);
    final song = job.result;
    final ok = song != null && !job.failed;
    final onlySound =
        ok && job.level == 'audio' && (job.a.isVideo || job.b.isVideo);
    final radius = BorderRadius.circular(20);
    final mid = Color.lerp(colors[0], colors[1], 0.5)!;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: AnimatedBuilder(
        animation: glow,
        builder: (context, child) {
          // From a soft halo to a bright one and back.
          final t = Curves.easeInOut.transform(glow.value);
          return DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                colors: ok
                    ? colors
                    : [scheme.error, scheme.error.withValues(alpha: 0.6)],
              ),
              boxShadow: [
                BoxShadow(
                  color: (ok ? mid : scheme.error).withValues(
                    alpha: 0.35 + 0.3 * t,
                  ),
                  blurRadius: 16 + 18 * t,
                  spreadRadius: 1 + 3 * t,
                ),
              ],
            ),
            child: child,
          );
        },
        child: Padding(
          padding: const EdgeInsets.all(1.8),
          child: Material(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.97),
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
              child: Row(
                children: [
                  if (ok)
                    CoverArt(song: song, size: 46, radius: 12)
                  else
                    SizedBox(
                      width: 46,
                      height: 46,
                      child: Icon(
                        Icons.error_outline_rounded,
                        color: scheme.error,
                        size: 30,
                      ),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            if (ok) ...[
                              Icon(
                                Icons.auto_awesome_rounded,
                                size: 16,
                                color: Color.lerp(mid, scheme.primary, 0.4),
                              ),
                              const SizedBox(width: 5),
                            ],
                            Flexible(
                              child: Text(
                                ok
                                    ? '¡Fusión lista!'
                                    : 'No se pudo crear la fusión',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          ok
                              ? (onlySound
                                    ? '${song.title} (solo el sonido: no se '
                                          'pudo crear el vídeo)'
                                    : song.title)
                              : '${job.a.title} × ${job.b.title}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (ok) ...[
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: onListen,
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: const Text('Escuchar'),
                    ),
                  ],
                  IconButton(
                    onPressed: onClose,
                    icon: const Icon(Icons.close_rounded, size: 20),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
