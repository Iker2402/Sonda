import 'dart:convert';

/// Turns what downloaded files carry (tags written by YouTube converters,
/// file names full of junk) into a clean title, artist, album, year and
/// description. Pure Dart, so it is unit-tested (test/metadata_test.dart).
class CleanTags {
  CleanTags({
    required this.title,
    this.artist,
    this.album,
    this.year,
    this.description,
  });

  final String title;
  final String? artist;
  final String? album;
  final int? year;
  final String? description;

  @override
  String toString() =>
      'CleanTags($title | $artist | $album | $year | ${description?.length})';
}

/// The best tags for a file from its own tags and its file name (without
/// extension). Tags win when they are good; the file name fills the gaps.
CleanTags cleanTags({
  String? title,
  String? artist,
  String? album,
  String? date,
  int? year,
  String? description,
  required String fileName,
  int? maxYear,
}) {
  final name = cleanFileName(fixMojibake(fileName));
  var t = _nonEmpty(fixMojibake(title ?? ''));
  var a = _nonEmpty(fixMojibake(artist ?? ''));
  if (t != null && _isPlaceholderTitle(t)) t = null;
  if (a != null && _isPlaceholderArtist(a)) a = null;

  // No title in the tags: the file name, which often is "Artist - Title".
  final fromTags = t != null;
  var rawTitle = t ?? name;
  rawTitle = stripTitleJunk(rawTitle);
  var outArtist = a == null ? null : cleanArtist(a);
  var outTitle = rawTitle;

  final split = splitArtistTitle(rawTitle);
  if (split != null) {
    final (left, right) = split;
    final channel = a == null || isChannelLike(a);
    if (channel || _same(left, outArtist) || _contains(left, outArtist)) {
      // "Artist - Title" (the tag artist is missing, a channel, or the same).
      outArtist = cleanArtist(left);
      outTitle = right;
    } else if (_same(right, outArtist)) {
      // "Title - Artist".
      outTitle = left;
    }
  } else if (!fromTags && outArtist == null) {
    outTitle = rawTitle;
  }
  // A title tag without the artist, but the file name has both.
  if (outArtist == null && fromTags) {
    final fromName = splitArtistTitle(stripTitleJunk(name));
    if (fromName != null && _same(fromName.$2, outTitle)) {
      outArtist = cleanArtist(fromName.$1);
    }
  }

  outTitle = _tidy(normalizeFeaturing(outTitle));
  if (outTitle.isEmpty) outTitle = _tidy(name).isEmpty ? fileName : _tidy(name);
  if (outArtist != null) {
    outArtist = _tidy(normalizeFeaturing(outArtist));
    if (outArtist.isEmpty) outArtist = null;
  }

  var outAlbum = _nonEmpty(fixMojibake(album ?? ''));
  if (outAlbum != null) {
    outAlbum = _tidy(stripTitleJunk(outAlbum));
    final low = outAlbum.toLowerCase();
    if (outAlbum.isEmpty ||
        _junkAlbums.contains(low) ||
        _same(outAlbum, outTitle) ||
        (a != null && isChannelLike(a) && _same(outAlbum, a))) {
      outAlbum = null;
    }
  }

  return CleanTags(
    title: outTitle,
    artist: outArtist,
    album: outAlbum,
    year:
        validYear(year, maxYear: maxYear) ?? parseYear(date, maxYear: maxYear),
    description: cleanDescription(description),
  );
}

const _junkAlbums = {
  'youtube',
  'unknown',
  'unknown album',
  'desconocido',
  'álbum desconocido',
  'album desconocido',
  'sin álbum',
  'single',
  'singles',
};

String? _nonEmpty(String s) {
  final t = s.replaceAll('\u0000', '').trim();
  return t.isEmpty ? null : t;
}

String _tidy(String s) => s
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'\(\s*\)|\[\s*\]'), '')
    .replaceAll(RegExp(r'^[\s\-–—|:·•,.]+|[\s\-–—|:·•,]+$'), '')
    .trim();

String _norm(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9áéíóúüñàèìòùç]'), '');

bool _same(String? a, String? b) {
  if (a == null || b == null) return false;
  final x = _norm(a), y = _norm(b);
  return x.isNotEmpty && x == y;
}

/// "Bad Bunny feat. X" contains "Bad Bunny".
bool _contains(String? a, String? b) {
  if (a == null || b == null) return false;
  final x = _norm(a), y = _norm(b);
  return y.length >= 3 && x.contains(y);
}

bool _isPlaceholderTitle(String t) {
  final s = t.toLowerCase().trim();
  return RegExp(
        r'^(track|pista|audio|untitled|sin t[ií]tulo|unknown|desconocido|video|vídeo|new recording|grabaci[oó]n)\s*\d*$',
      ).hasMatch(s) ||
      RegExp(r'^\d+$').hasMatch(s) ||
      RegExp(
        r'^(vid|img|aud|rec)[-_ ]?\d{6,}',
        caseSensitive: false,
      ).hasMatch(s);
}

bool _isPlaceholderArtist(String a) {
  final s = a.toLowerCase().trim();
  return const {
    'unknown',
    'unknown artist',
    'artista desconocido',
    'desconocido',
    'various',
    'various artists',
    'youtube',
    '<unknown>',
  }.contains(s);
}

/// Repairs UTF-8 text that was read as Latin-1 ("CanciÃ³n" -> "Canción").
String fixMojibake(String s) {
  if (!RegExp('[ÃÂâ][\u0080-¿]').hasMatch(s)) return s;
  if (s.codeUnits.any((c) => c > 0xFF)) return s;
  try {
    final fixed = utf8.decode(latin1.encode(s));
    return fixed;
  } catch (_) {
    return s;
  }
}

/// Removes what download sites and tools add to file names.
String cleanFileName(String name) {
  var s = name;
  // yt-dlp's default "Title [VIDEO_ID]".
  s = s.replaceAll(RegExp(r'\s*\[[A-Za-z0-9_-]{11}\]\s*$'), '');
  // Site names at the start: "y2mate.com - ", "[SPOTIFY-DOWNLOADER.COM] ".
  s = s.replaceAll(
    RegExp(
      r'^\s*[\[\(]?\s*(?:y2mate|yt1s|ytmp3|ytmp4|savefrom|ssyoutube|snaptube|vidmate|tubidy|mp3juices|spotify[- ]?downloader|spotifymate|spotidown|spotidownloader|x2download|ytop1|onlymp3|notube|flvto|320ytmp3|mp3cut|loader\.to|cnvmp3|ezmp3|tomp3|mp3hub|mp3download|yt5s|y2down|savetube|ytshorts\.savetube)(?:\.[a-z]{2,4}){0,2}\s*[\]\)]?\s*[-_–:|]*\s*',
      caseSensitive: false,
    ),
    '',
  );
  // Quality, bitrate and copy markers at the end.
  for (final re in [
    RegExp(
      r'[\s_-]*[\(\[]?\s*(?:2160|1440|1080|720|480|360|240|144)p(?:\d{2})?\s*[\)\]]?$',
      caseSensitive: false,
    ),
    RegExp(
      r'[\s_-]*[\(\[]?\s*(?:mp3[_\s-]?)?\d{2,3}\s?k(?:bps)?\s*[\)\]]?$',
      caseSensitive: false,
    ),
    RegExp(r'[\s_-]*[\(\[]?\s*mp3cut\.net\s*[\)\]]?$', caseSensitive: false),
    RegExp(r'\s*[\(\[]\d{1,2}[\)\]]$'),
    RegExp(r'\s*-\s*(?:copia|copy)(?:\s*\(\d+\))?$', caseSensitive: false),
  ]) {
    s = s.replaceAll(re, '');
  }
  // Underscores used as spaces.
  if (!s.contains(' ') || '_'.allMatches(s).length >= 2) {
    s = s.replaceAll('_', ' ');
  }
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Words that mark a bracket or a trailing part as "not the title".
final _junkWords = RegExp(
  r'\b(official|oficial|offizielles|officiel|video|vídeo|videoclip|clip|audio|lyrics?|letra|letras|visuali[sz]er|hd|hq|4k|8k|uhd|1080p|720p|mv|m/v|explicit|explícito|full album|en vivo oficial|music video|lyric video|video lyric|audio oficial|official audio|official video|video oficial|videoclip oficial|visualizer oficial|con letra)\b',
  caseSensitive: false,
);

/// Brackets that are part of the title and must stay.
final _keepWords = RegExp(
  r'\b(remix|mix|edit|live|en vivo|directo|acoustic|acústic[oa]|feat\.?|ft\.?|featuring|with|con|prod\.?|version|versión|cover|sped up|slowed|instrumental|karaoke|remaster(ed)?|reprise|demo|intro|outro|part|parte|vol\.?)\b',
  caseSensitive: false,
);

/// Takes "(Official Video)", "[4K]", "| Canal" and similar off a title.
String stripTitleJunk(String title) {
  var s = title;
  // Hashtags at the end ("#shorts #reggaeton").
  s = s.replaceAll(
    RegExp(
      r'(\s+#[a-záéíóúñ][\wáéíóúñ]*)+\s*$',
      caseSensitive: false,
      unicode: true,
    ),
    '',
  );
  // Bracketed groups made of junk words only.
  s = s.replaceAllMapped(RegExp(r'\s*[\(\[【]([^\)\]】]*)[\)\]】]'), (m) {
    final inner = m[1]!;
    if (_keepWords.hasMatch(inner)) return m[0]!;
    if (_junkWords.hasMatch(inner) || inner.trim().isEmpty) return '';
    return m[0]!;
  });
  // "Title | Official Video", "Title | Album", "Title || Canal": what
  // follows a bar is not part of the song's name, except sessions and
  // numbered series ("Quevedo || BZRP Music Sessions #52").
  final bars = s.split(RegExp(r'\s*\|\|?\s*'));
  if (bars.length > 1 && bars.first.trim().length >= 2) {
    final rest = bars.sublist(1).join(' ');
    final series = RegExp(
      r'\b(sessions?|session #?\d+)\b|#\d+|\b(vol\.?|part|parte|ep\.?)\s*\d+',
      caseSensitive: false,
    );
    if (!series.hasMatch(rest) || _junkWords.hasMatch(rest)) s = bars.first;
  }
  // "Title - Official Video" without brackets.
  s = s.replaceAll(
    RegExp(
      r'\s+[-–—]\s+(official|oficial|video|vídeo|videoclip|audio|lyrics?|letra)(\s+\w+){0,3}\s*$',
      caseSensitive: false,
    ),
    '',
  );
  // Quotes around the whole title.
  s = s.trim();
  final q = RegExp(
    r'^["“”«»‘’'
    "'"
    r']+(.+?)["“”«»‘’'
    "'"
    r']+$',
  ).firstMatch(s);
  if (q != null) s = q[1]!;
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// YouTube channels and labels, not artists.
bool isChannelLike(String a) => RegExp(
  r'(vevo$|\s-\s*topic$|\btopic$|\brecords?\b|\brecordings\b|\bmusic\b|\btv\b|\bchannel\b|\bofficial\b|\boficial\b|\bentertainment\b|\bstudios?\b|\bfilms?\b|\bproductions?\b|\byoutube\b|\blyrics?\b|\bletras?\b|\bhits\b|\bmix(es)?\b)',
  caseSensitive: false,
).hasMatch(a.trim());

/// "BadBunnyVEVO" -> "Bad Bunny", "Rosalía - Topic" -> "Rosalía".
String cleanArtist(String a) {
  var s = a.trim();
  s = s.replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '');
  final vevo = RegExp(r'\s*vevo$', caseSensitive: false);
  if (vevo.hasMatch(s)) {
    s = s.replaceAll(vevo, '');
    // VEVO channels are written together: split the words again.
    if (!s.contains(' ')) {
      s = s.replaceAllMapped(
        RegExp(r'(?<=[a-záéíóúñ])(?=[A-ZÁÉÍÓÚÑ])'),
        (_) => ' ',
      );
    }
  }
  s = s.replaceAll(
    RegExp(
      r'\s*[\(\[]?\b(official|oficial)\b[\)\]]?\s*$',
      caseSensitive: false,
    ),
    '',
  );
  // "A/B" or "A; B" -> "A, B".
  s = s.replaceAll(RegExp(r'\s*[/;]\s*'), ', ');
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// "Artist - Title" (also with – or —). Returns null without a separator.
(String, String)? splitArtistTitle(String s) {
  final m = RegExp(r'^(.+?)\s+[-–—]\s+(.+)$').firstMatch(s.trim());
  if (m == null) return null;
  final left = m[1]!.trim(), right = m[2]!.trim();
  if (left.isEmpty || right.isEmpty) return null;
  // "01 - Title": a track number, not an artist.
  if (RegExp(r'^\d{1,3}$').hasMatch(left)) return null;
  return (left, right);
}

/// "ft.", "Ft", "feat" -> "feat.".
String normalizeFeaturing(String s) => s.replaceAllMapped(
  RegExp(r'(\(|\s)(?:ft\.?|feat\.?|featuring)\s+', caseSensitive: false),
  (m) => '${m[1]}feat. ',
);

/// A sensible release year, or null (0, 1, 9999... are not years).
int? validYear(int? y, {int? maxYear}) {
  final max = maxYear ?? DateTime.now().year + 1;
  return y != null && y >= 1900 && y <= max ? y : null;
}

/// The year in "2023", "2023-10-15", "20231015" or "15/10/2023".
int? parseYear(String? date, {int? maxYear}) {
  if (date == null) return null;
  final m = RegExp(r'(?<!\d)(19\d{2}|20\d{2})(?=\d{4}(?!\d)|\D|$)')
      .firstMatch(date);
  if (m == null) return null;
  return validYear(int.parse(m[1]!), maxYear: maxYear);
}

/// Trimmed, without iTunes' technical comments, at most 2000 characters.
String? cleanDescription(String? d) {
  if (d == null) return null;
  var s = fixMojibake(d).replaceAll('\u0000', '').replaceAll('\r\n', '\n');
  s = s.trim();
  if (s.isEmpty) return null;
  // Encoder notes and iTunes data, not a description.
  if (RegExp(
    r'^(itun|lavf|lame|encoded by|(?:[0-9a-f]{8}\s+){2,}[0-9a-f]{8}\s*$)',
    caseSensitive: false,
  ).hasMatch(s)) {
    return null;
  }
  if (s.length > 2000) s = '${s.substring(0, 2000).trimRight()}…';
  return s;
}
