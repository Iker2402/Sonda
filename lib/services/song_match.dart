// Telling whether two songs are the same one, even when they are written
// differently: "Bohemian Rhapsody - Remastered 2011" by "Queen" and
// "bohemian rhapsody (Official Video)" by "QUEEN" are the same song; the
// live version is not. Used to find the songs repeated in the library and
// to bring playlists from Spotify.

const _from = 'áàäâãåéèëêíìïîóòöôõúùüûñçýÿ';
const _to = 'aaaaaaeeeeiiiiooooouuuuncyy';

/// Lower case, without accents.
String plainLower(String s) {
  final lower = s.toLowerCase();
  final b = StringBuffer();
  for (final r in lower.runes) {
    final ch = String.fromCharCode(r);
    final i = _from.indexOf(ch);
    b.write(i >= 0 ? _to[i] : ch);
  }
  return b.toString();
}

String _words(String s) => s.replaceAll(RegExp(r'[^a-z0-9ñ]+'), ' ').trim();

/// What makes a different recording of the same song. Remasters, the
/// "official video" and the like do not.
final _versionWord = RegExp(
  r'\b(live|en vivo|en directo|directo|remix|acoustic|acustic[oa]|unplugged|'
  r'instrumental|karaoke|cover|demo|reprise|slowed|sped up|nightcore|8d)\b',
);

String _versionTag(String text) {
  final tags = <String>{};
  for (final m in _versionWord.allMatches(text)) {
    tags.add(switch (m[1]!) {
      'en vivo' || 'en directo' || 'directo' => 'live',
      'acustico' || 'acustica' || 'unplugged' => 'acoustic',
      final w => w,
    });
  }
  return (tags.toList()..sort()).join(' ');
}

/// The title reduced to what identifies the song: no "feat.", no
/// "(Remastered 2011)", "(Official Video)" or " - 2015 Remaster", but
/// keeping "live", "remix", "acoustic"... as a mark of their own.
String titleKey(String title) {
  var t = plainLower(title);
  // "(feat. X)", "[ft. X]" and a trailing "feat. X".
  t = t.replaceAll(
    RegExp(r'[\(\[]\s*(feat|ft|featuring|con)\b\.?[^\)\]]*[\)\]]'),
    ' ',
  );
  t = t.replaceAll(RegExp(r'\s(feat|ft|featuring)\b\.?\s.*$'), ' ');
  final tags = <String>[];
  t = t.replaceAllMapped(RegExp(r'[\(\[]([^\)\]]*)[\)\]]'), (m) {
    final tag = _versionTag(m[1]!);
    if (tag.isNotEmpty) tags.add(tag);
    return ' ';
  });
  final dash = RegExp(r'\s[-–—]\s+(.*)$').firstMatch(t);
  if (dash != null) {
    final tag = _versionTag(dash[1]!);
    if (tag.isNotEmpty) tags.add(tag);
    t = t.substring(0, dash.start);
  }
  final core = _words(t);
  if (core.isEmpty) return _words(plainLower(title));
  return tags.isEmpty ? core : '$core · ${tags.join(' ')}';
}

/// The main artist, plain: "Queen & David Bowie" → "queen",
/// "The Beatles" → "beatles". Empty for an unknown artist.
String artistKey(String artist, {String? unknown}) {
  if (unknown != null && artist == unknown) return '';
  final all = _artists(artist);
  return all.isEmpty ? '' : all.first;
}

/// Every artist named in [artist] ("A, B & C feat. D"), plain.
Set<String> artistKeys(String artist) => _artists(artist).toSet();

final _artistSplit = RegExp(
  r'\s*(?:,|;|/|&|\+|\bx\b|\by\b|\band\b|\bfeat\b\.?|\bft\b\.?|'
  r'\bfeaturing\b|\bwith\b|\bcon\b)\s*',
);

List<String> _artists(String artist) =>
    plainLower(artist)
        .split(_artistSplit)
        .map(_words)
        .map((a) => a.startsWith('the ') ? a.substring(4) : a)
        .where((a) => a.isNotEmpty)
        .toList();
