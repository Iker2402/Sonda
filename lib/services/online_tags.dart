import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/song.dart';
import '../test_mode.dart';
import 'library_service.dart';
import 'settings_service.dart';
import 'song_match.dart';

/// What MusicBrainz knows about a song: its album, the year it came out,
/// its genre and where its cover is (Cover Art Archive). Both are free and
/// open, with no account; Sonda only asks when there is internet and only
/// fills in what the song lacks.
class OnlineMatch {
  const OnlineMatch({
    this.album,
    this.year,
    this.genre,
    this.releaseId,
    this.releaseGroupId,
  });

  final String? album;
  final int? year;
  final String? genre;
  final String? releaseId;
  final String? releaseGroupId;
}

class OnlineTags {
  /// Changed by the tests to a local server.
  @visibleForTesting
  static Uri musicBrainz = Uri.https('musicbrainz.org');
  @visibleForTesting
  static Uri coverArt = Uri.https('coverartarchive.org');

  /// MusicBrainz asks for one question per second at most.
  static const _gap = Duration(milliseconds: 1100);
  static DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  /// MusicBrainz asks every app to say who it is (with a way to reach it).
  static const userAgent = 'Sonda/1.20 ( https://github.com/Iker2402 )';

  static HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..userAgent = userAgent;

  /// Whether Sonda may look things up by itself now: there is internet and,
  /// on the phone, it is not mobile data.
  static Future<bool> canRunByItself() async {
    if (!Platform.isAndroid) return true;
    try {
      final net = await const MethodChannel('sonda/device')
          .invokeMapMethod<String, dynamic>('network');
      return net?['online'] == true && net?['metered'] != true;
    } catch (_) {
      return false;
    }
  }

  /// The best match for [s], or null when MusicBrainz does not have it
  /// clearly. Throws [SocketException] (or a timeout) without internet, so
  /// the caller can try again later.
  static Future<OnlineMatch?> find(
    Song s, {
    required String unknownArtist,
  }) async {
    final title = s.title.trim();
    if (title.isEmpty || s.artist == unknownArtist) return null;
    final artist = s.artist.trim();
    if (artist.isEmpty) return null;
    // The main artist only: "A feat. B" is credited as just "A" at times.
    final main = artist
        .split(
          RegExp(
            r'\s*(?:,|;|&|\s(?:feat|ft)\.?\s|\sfeaturing\s|\sx\s)\s*',
            caseSensitive: false,
          ),
        )
        .first
        .trim();
    final query =
        'recording:"${_escape(title)}" AND artist:"${_escape(main.isEmpty ? artist : main)}"';
    final client = _client();
    try {
      final json = await _getJson(
        client,
        musicBrainz.replace(
          path: '/ws/2/recording',
          queryParameters: {'query': query, 'fmt': 'json', 'limit': '15'},
        ),
        throttle: true,
      );
      if (json is! Map<String, dynamic>) return null;
      return pickMatch(s, json);
    } finally {
      client.close(force: true);
    }
  }

  /// The cover of [m]'s release (or its release group) at about 500 px.
  static Future<Uint8List?> cover(OnlineMatch m) async {
    final client = _client();
    try {
      for (final path in [
        if (m.releaseId != null) '/release/${m.releaseId}/front-500',
        if (m.releaseGroupId != null)
          '/release-group/${m.releaseGroupId}/front-500',
      ]) {
        final req = await client.getUrl(coverArt.replace(path: path));
        final res = await req.close().timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) {
          await res.drain<void>();
          continue;
        }
        final b = BytesBuilder(copy: false);
        await for (final chunk in res.timeout(const Duration(seconds: 20))) {
          b.add(chunk);
          if (b.length > 8 << 20) break; // never a whole poster
        }
        if (b.length > 1000) return b.takeBytes();
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Whether [s] lacks something MusicBrainz could fill in.
  static bool needs(Song s) =>
      s.artist != LibraryService.unknownArtist &&
      s.title.trim().isNotEmpty &&
      (s.album.trim().isEmpty ||
          s.year == null ||
          (s.genre ?? '').trim().isEmpty ||
          s.coverFile == null);

  /// Fills in what [s] lacks (album, year, genre, cover) and never touches
  /// what it has. Returns what changed, in words; empty when MusicBrainz
  /// does not know the song. Throws without internet.
  static Future<List<String>> complete(LibraryService lib, Song s) async {
    final m = await find(s, unknownArtist: LibraryService.unknownArtist);
    if (m == null) return const [];
    final changed = <String>[];
    if (s.album.trim().isEmpty && (m.album ?? '').trim().isNotEmpty) {
      s.album = m.album!.trim();
      changed.add('álbum');
    }
    if (s.year == null && m.year != null) {
      s.year = m.year;
      changed.add('año');
    }
    if ((s.genre ?? '').trim().isEmpty && m.genre != null) {
      s.genre = m.genre;
      changed.add('género');
    }
    if (s.coverFile == null) {
      final bytes = await cover(m);
      if (bytes != null && await lib.setCoverFromBytes(s, bytes)) {
        changed.add('portada');
        lib.onCoverChanged?.call(s);
      }
    }
    if (changed.isNotEmpty) lib.update(s);
    return changed;
  }

  static bool _running = false;

  /// «Buscando datos: 3 de 40» while the automatic pass runs.
  static final ValueNotifier<String?> progress = ValueNotifier(null);

  /// The automatic pass: every song that lacks something and was never
  /// looked up, newest first, one at a time. It stops without internet
  /// (or on mobile data) and carries on the next time.
  static Future<void> runByItself(
    LibraryService lib,
    SettingsService settings,
  ) async {
    if (_running || !settings.autoOnlineTags || sondaTestMode) return;
    _running = true;
    try {
      final tried = settings.onlineTagsTried.toList();
      final done = tried.toSet();
      final pending =
          lib.allSongs.where((s) => !done.contains(s.id) && needs(s)).toList()
            ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
      for (final (i, s) in pending.indexed) {
        if (!settings.autoOnlineTags || !await canRunByItself()) break;
        progress.value = 'Buscando datos: ${i + 1} de ${pending.length}';
        try {
          await complete(lib, s);
        } on IOException {
          break; // no internet: next time
        } on TimeoutException {
          break;
        } catch (e) {
          debugPrint('MusicBrainz: $e');
        }
        tried.add(s.id);
        settings.onlineTagsTried = tried;
      }
    } finally {
      _running = false;
      progress.value = null;
    }
  }

  static String _escape(String s) =>
      s.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

  static Future<Object?> _getJson(
    HttpClient client,
    Uri uri, {
    bool throttle = false,
  }) async {
    if (throttle) {
      final wait = _last.add(_gap).difference(DateTime.now());
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      _last = DateTime.now();
    }
    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final res = await req.close().timeout(const Duration(seconds: 20));
    if (res.statusCode == 503) {
      // Too many questions at once: one more try a bit later.
      await res.drain<void>();
      await Future<void>.delayed(const Duration(seconds: 2));
      _last = DateTime.now();
      final again = await (await client.getUrl(uri))
          .close()
          .timeout(const Duration(seconds: 20));
      if (again.statusCode != 200) {
        await again.drain<void>();
        return null;
      }
      return jsonDecode(await again.transform(utf8.decoder).join());
    }
    if (res.statusCode != 200) {
      await res.drain<void>();
      return null;
    }
    return jsonDecode(await res.transform(utf8.decoder).join());
  }

  /// Chooses among MusicBrainz's answer (a recording search): the same
  /// title, artist and length, and of its releases the original album.
  @visibleForTesting
  static OnlineMatch? pickMatch(Song s, Map<String, dynamic> json) {
    final recordings = (json['recordings'] as List?) ?? const [];
    final wantTitle = titleKey(s.title);
    final wantArtists = artistKeys(s.artist);
    final room = s.isVideo ? 15000 : 6000;
    final good = <Map<String, dynamic>>[];
    for (final r in recordings.whereType<Map<String, dynamic>>()) {
      if (((r['score'] as num?) ?? 0) < 70) continue;
      if (titleKey(r['title'] as String? ?? '') != wantTitle) continue;
      final credit = _credit(r['artist-credit']);
      if (artistKeys(credit).intersection(wantArtists).isEmpty) continue;
      final len = (r['length'] as num?)?.toInt() ?? 0;
      if (s.durationMs > 0 && len > 0 && (len - s.durationMs).abs() > room) {
        continue;
      }
      good.add(r);
    }
    if (good.isEmpty) return null;

    // The year it first came out: the earliest of the matching recordings.
    int? year;
    for (final r in good) {
      final y = _year(r['first-release-date']);
      if (y != null && (year == null || y < year)) year = y;
    }

    // The genre most people tagged, if it is a real genre.
    final tagCount = <String, int>{};
    for (final r in good) {
      for (final t
          in ((r['tags'] as List?) ?? const [])
              .whereType<Map<String, dynamic>>()) {
        final name = (t['name'] as String? ?? '').toLowerCase().trim();
        final count = (t['count'] as num?)?.toInt() ?? 0;
        if (count > 0 && knownGenres.containsKey(name)) {
          tagCount[name] = (tagCount[name] ?? 0) + count;
        }
      }
    }
    final topTag = tagCount.entries.isEmpty
        ? null
        : (tagCount.entries.toList()..sort((a, b) => b.value - a.value))
              .first
              .key;

    // The release: the album it belongs to, not a compilation.
    final wantAlbum = s.album.trim().isEmpty ? null : titleKey(s.album);
    Map<String, dynamic>? best;
    var bestScore = -1 << 30;
    String? bestDate;
    for (final r in good) {
      final credit = _credit(r['artist-credit']);
      for (final rel
          in ((r['releases'] as List?) ?? const [])
              .whereType<Map<String, dynamic>>()) {
        final group = rel['release-group'] as Map<String, dynamic>?;
        final type = group?['primary-type'] as String?;
        final secondary = (group?['secondary-types'] as List?) ?? const [];
        final relCredit = rel['artist-credit'] == null
            ? credit
            : _credit(rel['artist-credit']);
        var score = 0;
        if (wantAlbum != null &&
            titleKey(rel['title'] as String? ?? '') == wantAlbum) {
          score += 50;
        }
        if (rel['status'] == 'Official') score += 20;
        score += switch (type) {
          'Album' => 20,
          'EP' => 10,
          'Single' => 5,
          _ => 0,
        };
        if (secondary.isNotEmpty) score -= 15;
        if (plainLower(relCredit) == 'various artists') score -= 20;
        final date = rel['date'] as String? ?? '9999';
        final better =
            score > bestScore ||
            (score == bestScore && date.compareTo(bestDate ?? '9999') < 0);
        if (better) {
          best = rel;
          bestScore = score;
          bestDate = date;
        }
      }
    }
    final group = best?['release-group'] as Map<String, dynamic>?;
    return OnlineMatch(
      album: (group?['title'] as String?) ?? (best?['title'] as String?),
      year: year,
      genre: topTag == null ? null : knownGenres[topTag],
      releaseId: best?['id'] as String?,
      releaseGroupId: group?['id'] as String?,
    );
  }

  static String _credit(Object? credit) {
    if (credit is! List) return '';
    final b = StringBuffer();
    for (final c in credit.whereType<Map<String, dynamic>>()) {
      b
        ..write(c['name'] ?? (c['artist'] as Map?)?['name'] ?? '')
        ..write(c['joinphrase'] ?? '');
    }
    return b.toString();
  }

  static int? _year(Object? date) {
    if (date is! String || date.length < 4) return null;
    final y = int.tryParse(date.substring(0, 4));
    return y == null || y < 1900 ? null : y;
  }

  /// MusicBrainz tags that are genres, and how Sonda writes them.
  static const knownGenres = {
    'rock': 'Rock',
    'pop': 'Pop',
    'pop rock': 'Pop rock',
    'hard rock': 'Hard rock',
    'soft rock': 'Soft rock',
    'classic rock': 'Rock clásico',
    'alternative rock': 'Rock alternativo',
    'alternative': 'Alternativa',
    'indie': 'Indie',
    'indie rock': 'Indie rock',
    'indie pop': 'Indie pop',
    'punk': 'Punk',
    'punk rock': 'Punk rock',
    'pop punk': 'Pop punk',
    'grunge': 'Grunge',
    'emo': 'Emo',
    'metal': 'Metal',
    'heavy metal': 'Heavy metal',
    'nu metal': 'Nu metal',
    'progressive rock': 'Rock progresivo',
    'psychedelic rock': 'Rock psicodélico',
    'blues rock': 'Blues rock',
    'new wave': 'New wave',
    'post-punk': 'Post-punk',
    'synth-pop': 'Synth-pop',
    'synthpop': 'Synth-pop',
    'electropop': 'Electropop',
    'dance-pop': 'Dance pop',
    'dance': 'Dance',
    'electronic': 'Electrónica',
    'electronica': 'Electrónica',
    'edm': 'EDM',
    'house': 'House',
    'deep house': 'Deep house',
    'tech house': 'Tech house',
    'techno': 'Techno',
    'trance': 'Trance',
    'dubstep': 'Dubstep',
    'drum and bass': 'Drum and bass',
    'eurodance': 'Eurodance',
    'disco': 'Disco',
    'funk': 'Funk',
    'soul': 'Soul',
    'r&b': 'R&B',
    'rhythm and blues': 'R&B',
    'contemporary r&b': 'R&B',
    'hip hop': 'Hip hop',
    'hip-hop': 'Hip hop',
    'rap': 'Rap',
    'trap': 'Trap',
    'latin trap': 'Trap latino',
    'reggaeton': 'Reguetón',
    'reggaetón': 'Reguetón',
    'latin': 'Latina',
    'latin pop': 'Pop latino',
    'urbano latino': 'Urbano latino',
    'dembow': 'Dembow',
    'salsa': 'Salsa',
    'bachata': 'Bachata',
    'merengue': 'Merengue',
    'cumbia': 'Cumbia',
    'flamenco': 'Flamenco',
    'rumba': 'Rumba',
    'rumba flamenca': 'Rumba',
    'copla': 'Copla',
    'bolero': 'Bolero',
    'tango': 'Tango',
    'bossa nova': 'Bossa nova',
    'reggae': 'Reggae',
    'ska': 'Ska',
    'jazz': 'Jazz',
    'blues': 'Blues',
    'gospel': 'Gospel',
    'country': 'Country',
    'folk': 'Folk',
    'folk rock': 'Folk rock',
    'singer-songwriter': 'Cantautor',
    'classical': 'Clásica',
    'opera': 'Ópera',
    'soundtrack': 'Banda sonora',
    'ambient': 'Ambient',
    'lo-fi': 'Lo-fi',
    'chillout': 'Chillout',
    'downtempo': 'Downtempo',
    'trip hop': 'Trip hop',
    'k-pop': 'K-pop',
    'j-pop': 'J-pop',
    'afrobeats': 'Afrobeats',
    'schlager': 'Schlager',
    'chanson': 'Chanson',
  };
}
