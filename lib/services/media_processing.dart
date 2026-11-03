import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:image/image.dart' as img;
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:path/path.dart' as p;

import 'cover_crop.dart';
import 'frame_score.dart';
import 'metadata_cleaner.dart';
import 'mp4_tags.dart';

export 'frame_score.dart' show videoFrameScore, frameFeatures;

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
    this.description,
  });
  final String? title;
  final String? description;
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

/// Reads tags and embedded artwork from an audio/video file and cleans them
/// (see [cleanTags]). [originalName] is the file name the user imported,
/// without extension: it fills in what the tags lack.
Future<ProcessedMedia> processMediaFile({
  required String mediaPath,
  required String coversDir,
  required String id,
  String originalName = '',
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

    final extra = _extraTags(mediaPath);
    final tags = cleanTags(
      title: clean(meta?.title) ?? extra.title,
      artist: clean(meta?.artist) ?? extra.artist,
      album: clean(meta?.album),
      year: meta?.year?.year,
      date: extra.date,
      description: extra.description,
      fileName: originalName,
    );
    return ProcessedMedia(
      title: tags.title.isEmpty ? null : tags.title,
      artist: tags.artist,
      album: tags.album,
      durationMs: meta?.duration?.inMilliseconds,
      coverFile: cover?.fileName,
      seedColor: cover?.seedColor,
      lyrics: clean(meta?.lyrics),
      year: tags.year,
      genre: clean(meta?.genres.firstOrNull),
      description: tags.description,
    );
  });
}

/// What the general tag reader leaves out: the description and comment
/// (and, for MP4, the date as written).
({String? title, String? artist, String? date, String? description}) _extraTags(
  String path,
) {
  final ext = p.extension(path).toLowerCase();
  if (const {'.mp4', '.m4a', '.m4v', '.mov', '.aac'}.contains(ext)) {
    final t = readMp4TextTags(path);
    return (
      title: t['\u00A9nam'],
      artist: t['\u00A9ART'] ?? t['aART'],
      date: t['\u00A9day'],
      description: t['ldes'] ?? t['desc'] ?? t['\u00A9cmt'],
    );
  }
  String? description;
  String? date;
  String? text(Object? v) {
    final t = v?.toString().replaceAll('\u0000', '').trim();
    return t == null || t.isEmpty ? null : t;
  }

  try {
    // Mp3Metadata (COMM frames, TXXX) or VorbisMetadata (FLAC, Ogg, Opus).
    final dynamic all = readAllMetadata(File(path), getImage: false);
    if (ext == '.mp3') {
      // The year as written ("2023", or "20230728", which the general
      // reader turns into a nonsense date).
      date = text(all.year) ?? text(all.date);
      final custom = all.customMetadata as Map<String, String>;
      String? fromCustom(Set<String> keys) {
        for (final e in custom.entries) {
          if (keys.contains(e.key.toLowerCase())) return text(e.value);
        }
        return null;
      }

      description = fromCustom(const {'description', 'desc'});
      for (final c in all.comments as List) {
        final short = (c.shortDescription as String?) ?? '';
        if (short.toLowerCase().startsWith('itun')) continue;
        description ??= text(c.text);
      }
      // Some files keep the comment among the custom fields.
      description ??= fromCustom(const {'comment', 'comm'});
    } else if (const {'.flac', '.ogg', '.opus'}.contains(ext)) {
      final d = all.description as List<String>;
      final c = all.comment as List<String>;
      description = d.isNotEmpty ? d.first : (c.isNotEmpty ? c.first : null);
    }
  } catch (_) {
    description = null;
  }
  return (title: null, artist: null, date: date, description: description);
}

/// Cuts any picture to its best square ([smartSquare]), resizes it and
/// stores it as JPEG.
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

/// Cuts the picture embedded in a song again with [smartSquare], for covers
/// made before it existed. [hasPicture] is false when the file has none;
/// [cover] is null when the picture was already square (nothing changes).
Future<({bool hasPicture, CoverResult? cover})> recutEmbeddedCover({
  required String mediaPath,
  required String coversDir,
  required String id,
}) {
  return Isolate.run(() async {
    Picture? pic;
    try {
      final pics = readMetadata(File(mediaPath), getImage: true).pictures;
      if (pics.isNotEmpty) {
        pic = pics.firstWhere(
          (x) => x.pictureType == PictureType.coverFront,
          orElse: () => pics.first,
        );
      }
    } catch (_) {
      pic = null;
    }
    if (pic == null) return (hasPicture: false, cover: null);
    final decoded = img.decodeImage(pic.bytes);
    if (decoded == null) return (hasPicture: false, cover: null);
    final long = math.max(decoded.width, decoded.height);
    final short = math.min(decoded.width, decoded.height);
    final box = contentBox(decoded);
    final hasBars = box.width != decoded.width || box.height != decoded.height;
    if (long <= short * 1.02 && !hasBars) {
      return (hasPicture: true, cover: null);
    }
    return (
      hasPicture: true,
      cover: await _writeCoverImage(decoded, coversDir, id),
    );
  });
}

/// Picks the best frame as the cover: each frame is first cut to its best
/// square (without black bands, on the part with most to see, see
/// [smartSquare]), then the one that looks most like a cover wins (see
/// [videoFrameScore]).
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
      final square = smartSquare(frame);
      final score = videoFrameScore(square);
      if (score > bestScore) {
        bestScore = score;
        best = square;
      }
    }
    if (best == null) return null;
    return _writeCoverImage(best, coversDir, id);
  });
}

/// The cover score of each frame, cut to its square first (-1 when the
/// frame cannot be read): the first look over the whole video, to know
/// where to look closer.
Future<List<double>> scoreVideoFrames(List<Uint8List> frames) {
  return Isolate.run(() {
    return [for (final bytes in frames) _scoreFrame(bytes)];
  });
}

double _scoreFrame(Uint8List bytes) {
  final frame = img.decodeImage(bytes);
  if (frame == null) return -1;
  return videoFrameScore(smartSquare(frame));
}

Future<CoverResult?> _writeCoverImage(
  img.Image decoded,
  String coversDir,
  String id,
) async {
  final cut = smartSquare(decoded);
  final square = cut.width > coverSize
      ? img.copyResize(
          cut,
          width: coverSize,
          height: coverSize,
          interpolation: img.Interpolation.cubic,
        )
      : cut;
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
