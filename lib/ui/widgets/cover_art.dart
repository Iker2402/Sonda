import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';

/// Square cover. Uses the custom/embedded image, or a generated artwork based
/// on the song's colors so the library never looks empty.
class CoverArt extends StatelessWidget {
  const CoverArt({
    super.key,
    required this.song,
    this.size = 48,
    this.radius = 10,
    this.heroTag,
  });

  final Song? song;
  final double size;
  final double radius;
  final Object? heroTag;

  @override
  Widget build(BuildContext context) {
    final s = song;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final path = s == null ? null : library.coverPath(s);
    Widget child;
    if (path != null) {
      child = Image.file(
        File(path),
        key: ValueKey(path),
        width: size,
        height: size,
        fit: BoxFit.cover,
        // Decode at display size: keeps memory and battery use low.
        cacheWidth: (size * dpr).round(),
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => GeneratedCover(song: s, size: size),
      );
    } else {
      child = GeneratedCover(song: s, size: size);
    }
    Widget result = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(width: size, height: size, child: child),
    );
    if (heroTag != null) result = Hero(tag: heroTag!, child: result);
    return result;
  }
}

class GeneratedCover extends StatelessWidget {
  const GeneratedCover({super.key, required this.song, required this.size});
  final Song? song;
  final double size;

  @override
  Widget build(BuildContext context) {
    final base = Color(song?.themeColor ?? 0xFF7C4DFF);
    final hsl = HSLColor.fromColor(base);
    final c1 = hsl
        .withLightness((hsl.lightness * 0.55).clamp(0.12, 0.5))
        .toColor();
    final c2 = hsl.withHue((hsl.hue + 40) % 360).withLightness(0.55).toColor();
    final letter = (song?.title.trim().isNotEmpty ?? false)
        ? song!.title.trim()[0].toUpperCase()
        : '♪';
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c2, c1],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            right: -size * 0.15,
            bottom: -size * 0.2,
            child: Icon(
              Icons.graphic_eq_rounded,
              size: size * 0.8,
              color: Colors.white.withValues(alpha: 0.12),
            ),
          ),
          Center(
            child: Text(
              letter,
              style: TextStyle(
                fontSize: size * 0.42,
                fontWeight: FontWeight.w900,
                color: Colors.white.withValues(alpha: 0.92),
                height: 1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
