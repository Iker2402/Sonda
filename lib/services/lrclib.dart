import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/song.dart';

/// Lyrics from LRCLIB (lrclib.net): a free, open database of synced
/// lyrics, with no account and no key. Only used when asked, with
/// internet; what it finds is saved with the song and works offline after.
class LrcLib {
  static const _host = 'lrclib.net';

  /// Synced lyrics (LRC) if there are, otherwise plain text; null when
  /// LRCLIB does not have this song (or there is no connection).
  static Future<String?> find(Song s) async {
    final title = s.title.trim();
    final artist = s.artist.trim();
    if (title.isEmpty) return null;
    final secs = (s.durationMs / 1000).round();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..userAgent = 'Sonda (reproductor de musica)';
    try {
      // 1. Exact match: title, artist and duration (±2 s on their side).
      if (artist.isNotEmpty && secs > 0) {
        final exact = await _getJson(client, '/api/get', {
          'track_name': title,
          'artist_name': artist,
          if (s.album.trim().isNotEmpty) 'album_name': s.album.trim(),
          'duration': '$secs',
        });
        final text = _pick(exact);
        if (text != null) return text;
      }
      // 2. Search, and keep the closest duration (synced first).
      final results = await _getJson(client, '/api/search', {
        'track_name': title,
        if (artist.isNotEmpty) 'artist_name': artist,
      });
      if (results is! List || results.isEmpty) return null;
      Map<String, dynamic>? best;
      var bestScore = double.infinity;
      for (final r in results.whereType<Map<String, dynamic>>()) {
        if (_pick(r) == null) continue;
        final d = (r['duration'] as num?)?.toDouble() ?? 0;
        final off = secs > 0 && d > 0 ? (d - secs).abs() : 5.0;
        if (secs > 0 && d > 0 && off > 6) continue; // another version
        final score = off - (r['syncedLyrics'] != null ? 3 : 0);
        if (score < bestScore) {
          bestScore = score;
          best = r;
        }
      }
      return _pick(best);
    } catch (e) {
      debugPrint('LRCLIB: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String? _pick(Object? r) {
    if (r is! Map<String, dynamic>) return null;
    if (r['instrumental'] == true) return null;
    final synced = r['syncedLyrics'];
    if (synced is String && synced.trim().isNotEmpty) return synced;
    final plain = r['plainLyrics'];
    if (plain is String && plain.trim().isNotEmpty) return plain;
    return null;
  }

  static Future<Object?> _getJson(
    HttpClient client,
    String path,
    Map<String, String> query,
  ) async {
    final req = await client.getUrl(Uri.https(_host, path, query));
    final res = await req.close().timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      await res.drain<void>();
      return null;
    }
    final body = await res.transform(utf8.decoder).join();
    return jsonDecode(body);
  }
}
