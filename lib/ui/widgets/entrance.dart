import 'package:flutter/material.dart';

/// True once the app is on screen (the splash opened, or there was none).
/// Entrance animations wait for it.
final appRevealed = ValueNotifier<bool>(false);

/// Slides and fades [child] in once, when the app is revealed, [index]
/// steps after the first element. Mounted later (e.g. coming back to a
/// tab), it simply shows.
class Entrance extends StatefulWidget {
  const Entrance({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance>
    with SingleTickerProviderStateMixin {
  AnimationController? _c;

  static const _step = Duration(milliseconds: 70);
  static const _length = Duration(milliseconds: 650);

  @override
  void initState() {
    super.initState();
    if (appRevealed.value) return; // already on screen: no animation
    final delay = _step * widget.index.clamp(0, 10);
    _c = AnimationController(vsync: this, duration: delay + _length);
    appRevealed.addListener(_go);
  }

  void _go() {
    if (!appRevealed.value) return;
    appRevealed.removeListener(_go);
    _c?.forward();
  }

  @override
  void dispose() {
    appRevealed.removeListener(_go);
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null) return widget.child;
    final start =
        (_step * widget.index.clamp(0, 10)).inMilliseconds /
        c.duration!.inMilliseconds;
    final curve = CurvedAnimation(
      parent: c,
      curve: Interval(start, 1, curve: Curves.easeOutCubic),
    );
    return AnimatedBuilder(
      animation: curve,
      child: widget.child,
      builder: (context, child) {
        final v = curve.value;
        if (v >= 1) return child!;
        return Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, 28 * (1 - v)),
            child: Transform.scale(scale: 0.97 + 0.03 * v, child: child),
          ),
        );
      },
    );
  }
}
