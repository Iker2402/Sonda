import '../models/song.dart';
import 'audio_quality.dart';
import 'song_match.dart';

/// One song kept more than once in the library.
class DuplicateGroup {
  DuplicateGroup(List<Song> songs)
    : songs = List.unmodifiable(bestFirst(songs));

  /// The best copy first (see [bestFirst]).
  final List<Song> songs;

  Song get best => songs.first;

  /// Stays the same while the group has the same songs: used to remember
  /// the groups the user said are not the same song.
  String get key => (songs.map((s) => s.id).toList()..sort()).join('+');
}

/// Two copies are the same song when the title says so (see [titleKey]),
/// the artists match (or one is unknown) and they last about the same.
/// [ignored] holds the [DuplicateGroup.key] of groups to leave out.
List<DuplicateGroup> findDuplicates(
  Iterable<Song> songs, {
  required String unknownArtist,
  Set<String> ignored = const {},
}) {
  final byTitle = <String, List<Song>>{};
  for (final s in songs) {
    final k = titleKey(s.title);
    if (k.isEmpty) continue;
    (byTitle[k] ??= []).add(s);
  }
  final groups = <DuplicateGroup>[];
  for (final list in byTitle.values) {
    if (list.length < 2) continue;
    // Joins every pair that is the same song (union-find).
    final parent = List<int>.generate(list.length, (i) => i);
    int root(int i) {
      while (parent[i] != i) {
        parent[i] = parent[parent[i]];
        i = parent[i];
      }
      return i;
    }

    for (var i = 0; i < list.length; i++) {
      for (var j = i + 1; j < list.length; j++) {
        if (_same(list[i], list[j], unknownArtist)) {
          parent[root(j)] = root(i);
        }
      }
    }
    final clusters = <int, List<Song>>{};
    for (var i = 0; i < list.length; i++) {
      (clusters[root(i)] ??= []).add(list[i]);
    }
    for (final c in clusters.values) {
      if (c.length < 2) continue;
      final g = DuplicateGroup(c);
      if (!ignored.contains(g.key)) groups.add(g);
    }
  }
  groups.sort(
    (a, b) => a.best.title.toLowerCase().compareTo(b.best.title.toLowerCase()),
  );
  return groups;
}

bool _same(Song a, Song b, String unknownArtist) {
  final aa = artistKey(a.artist, unknown: unknownArtist);
  final ba = artistKey(b.artist, unknown: unknownArtist);
  final artistsKnown = aa.isNotEmpty && ba.isNotEmpty;
  if (artistsKnown) {
    final shared =
        aa == ba ||
        artistKeys(a.artist).intersection(artistKeys(b.artist)).isNotEmpty;
    if (!shared) return false;
  }
  if (a.durationMs <= 0 || b.durationMs <= 0) {
    // Without lengths only a known, matching artist is enough.
    return artistsKnown;
  }
  // A music video often has a short intro or ending: a bit more room for
  // a video next to an audio file.
  final room = a.isVideo != b.isVideo ? 12000 : 4000;
  return (a.durationMs - b.durationMs).abs() <= room;
}

/// Best copy first: the better real quality, then lossless, then the one
/// heard more, then the oldest in the library.
List<Song> bestFirst(List<Song> songs) {
  int rank(Song s) {
    final q = describeQuality(s);
    // Not measured yet: in the middle.
    return q == null ? 3 : q.level.index;
  }

  final sorted = [...songs];
  sorted.sort((a, b) {
    final q = rank(a).compareTo(rank(b));
    if (q != 0) return q;
    final la = losslessExtensions.contains(_ext(a)) ? 0 : 1;
    final lb = losslessExtensions.contains(_ext(b)) ? 0 : 1;
    if (la != lb) return la.compareTo(lb);
    final plays = b.playCount.compareTo(a.playCount);
    if (plays != 0) return plays;
    return a.addedAt.compareTo(b.addedAt);
  });
  return sorted;
}

String _ext(Song s) {
  final i = s.fileName.lastIndexOf('.');
  return i < 0 ? '' : s.fileName.substring(i).toLowerCase();
}
