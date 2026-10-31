import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:image/image.dart' as img;
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:path/path.dart' as p;

/// Heavy work (tag parsing, image decoding) runs in a background isolate so
/// the UI never stutters while importing.
class ProcessedMedia {
  ProcessedMedia({
    this.title,
    this.artist,
    this.album,
    this.durationMs,
    this.coverFile,
    this.seedColor,
    this.lyrics,
    this.year,
    this.genre,
  });
  final String? title;
  final int? year;
  final String? genre;
  final String? artist;
  final String? album;
  final int? durationMs;
  final String? coverFile;
  final int? seedColor;
  final String? lyrics;
}

class CoverResult {
  CoverResult(this.fileName, this.seedColor);
  final String fileName;
  final int? seedColor;
}

const coverSize = 640;

/// Reads tags and embedded artwork from an audio/video file.
Future<ProcessedMedia> processMediaFile({
  required String mediaPath,
  required String coversDir,
  required String id,
}) {
  return Isolate.run(() async {
    AudioMetadata? meta;
    try {
      meta = readMetadata(File(mediaPath), getImage: true);
    } catch (_) {
      meta = null;
    }
    CoverResult? cover;
    final pics = meta?.pictures ?? const <Picture>[];
    if (pics.isNotEmpty) {
      final front = pics.firstWhere(
        (pic) => pic.pictureType == PictureType.coverFront,
        orElse: () => pics.first,
      );
      cover = await _writeCover(front.bytes, coversDir, id);
    }
    String? clean(String? s) {
      final t = s?.replaceAll('\u0000', '').trim();
      return (t == null || t.isEmpty) ? null : t;
    }

    return ProcessedMedia(
      title: clean(meta?.title),
      artist: clean(meta?.artist),
      album: clean(meta?.album),
      durationMs: meta?.duration?.inMilliseconds,
      coverFile: cover?.fileName,
      seedColor: cover?.seedColor,
      lyrics: clean(meta?.lyrics),
      year: meta?.year?.year,
      genre: clean(meta?.genres.firstOrNull),
    );
  });
}

/// Crops any picture to a square, resizes it and stores it as JPEG.
Future<CoverResult?> processCoverImage({
  required Uint8List bytes,
  required String coversDir,
  required String id,
}) {
  return Isolate.run(() => _writeCover(bytes, coversDir, id));
}

Future<CoverResult?> _writeCover(
  Uint8List bytes,
  String coversDir,
  String id,
) async {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  return _writeCoverImage(decoded, coversDir, id);
}

/// Picks the most colourful frame (and, for wide videos, the most colourful
/// square inside it: left, centre or right) and stores it as the cover.
Future<CoverResult?> coverFromVideoFrames({
  required List<Uint8List> frames,
  required String coversDir,
  required String id,
}) {
  return Isolate.run(() async {
    img.Image? best;
    var bestScore = -1.0;
    for (final bytes in frames) {
      final frame = img.decodeImage(bytes);
      if (frame == null) continue;
      final side = math.min(frame.width, frame.height);
      final offsets = frame.width > frame.height
          ? [(frame.width - side) ~/ 2, 0, frame.width - side]
          : [(frame.height - side) ~/ 2];
      for (final o in offsets) {
        final crop = frame.width > frame.height
            ? img.copyCrop(frame, x: o, y: 0, width: side, height: side)
            : img.copyCrop(frame, x: 0, y: o, width: side, height: side);
        final score = videoFrameScore(
          img.copyResize(crop, width: 48, height: 48),
        );
        // A small bonus for the centre: that is usually where the action is.
        final s = o == offsets.first ? score * 1.08 : score;
        if (s > bestScore) {
          bestScore = s;
          best = crop;
        }
      }
    }
    if (best == null) return null;
    return _writeCoverImage(best, coversDir, id);
  });
}

/// How good a (small) picture is as a cover: colourful (Hasler and
/// Süsstrunk's colourfulness), neither too dark nor washed out, and with
/// some contrast. Black frames, fades and plain text score near zero.
double videoFrameScore(img.Image small) {
  var n = 0;
  double sRg = 0, sYb = 0, sRg2 = 0, sYb2 = 0, sL = 0, sL2 = 0;
  for (final px in small) {
    final r = px.r.toDouble(), g = px.g.toDouble(), b = px.b.toDouble();
    final rg = r - g;
    final yb = 0.5 * (r + g) - b;
    final l = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
    sRg += rg;
    sYb += yb;
    sRg2 += rg * rg;
    sYb2 += yb * yb;
    sL += l;
    sL2 += l * l;
    n++;
  }
  if (n == 0) return 0;
  final mRg = sRg / n, mYb = sYb / n;
  final vRg = math.max(0.0, sRg2 / n - mRg * mRg);
  final vYb = math.max(0.0, sYb2 / n - mYb * mYb);
  final colourful =
      math.sqrt(vRg + vYb) + 0.3 * math.sqrt(mRg * mRg + mYb * mYb);
  final mL = sL / n;
  final stdL = math.sqrt(math.max(0.0, sL2 / n - mL * mL));
  double smooth(double a, double b, double x) {
    final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  final exposure = smooth(0.06, 0.22, mL) * (1 - smooth(0.82, 0.97, mL));
  final contrast = 0.5 + 0.5 * smooth(0.03, 0.12, stdL);
  return colourful * exposure * contrast;
}

Future<CoverResult?> _writeCoverImage(
  img.Image decoded,
  String coversDir,
  String id,
) async {
  final square = img.copyResizeCropSquare(
    decoded,
    size: decoded.width < coverSize || decoded.height < coverSize
        ? (decoded.width < decoded.height ? decoded.width : decoded.height)
        : coverSize,
    interpolation: img.Interpolation.cubic,
  );
  // Version the file name so Flutter's image cache picks up changes.
  final name = '${id}_${DateTime.now().millisecondsSinceEpoch}.jpg';
  await File(p.join(coversDir, name))
      .writeAsBytes(img.encodeJpg(square, quality: 90));
  final seed = await _seedFromImage(square);
  return CoverResult(name, seed);
}

Future<int?> _seedFromImage(img.Image image) async {
  try {
    final small = img.copyResize(image, width: 96, height: 96);
    final pixels = <int>[];
    for (final px in small) {
      final a = px.a.toInt();
      if (a < 255) continue;
      pixels.add(
        (a << 24) | (px.r.toInt() << 16) | (px.g.toInt() << 8) | px.b.toInt(),
      );
    }
    if (pixels.isEmpty) return null;
    final result = await QuantizerCelebi().quantize(pixels, 128);
    final ranked = Score.score(result.colorToCount, desired: 1);
    return ranked.first;
  } catch (_) {
    return null;
  }
}
