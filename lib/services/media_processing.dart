import 'dart:io';
import 'dart:isolate';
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
