import 'package:path/path.dart' as p;

/// Visual style variants a song can use for its dynamic theme.
enum SongStyle { vibrante, expresivo, suave, neon, monocromo }

extension SongStyleLabel on SongStyle {
  String get label => switch (this) {
    SongStyle.vibrante => 'Vibrante',
    SongStyle.expresivo => 'Expresivo',
    SongStyle.suave => 'Suave',
    SongStyle.neon => 'Neón',
    SongStyle.monocromo => 'Monocromo',
  };
}

const videoExtensions = {'.mp4', '.m4v', '.mov', '.mkv', '.webm'};
const audioExtensions = {
  '.mp3',
  '.m4a',
  '.aac',
  '.flac',
  '.wav',
  '.ogg',
  '.opus',
  '.wma',
  '.alac',
};

class Song {
  Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.fileName,
    required this.addedAt,
    this.durationMs = 0,
    this.coverFile,
    this.lyricsFile,
    this.seedColor,
    this.customColor,
    this.style,
    this.favorite = false,
    this.playCount = 0,
    this.lastPlayedAt = 0,
    this.sourceKey,
    this.gain = 1.0,
    this.year,
    this.genre,
  });

  final String id;
  String title;
  String artist;
  String album;

  /// File name inside the app's music folder.
  final String fileName;
  int durationMs;

  /// File name inside the covers folder (square JPEG).
  String? coverFile;

  /// File name inside the lyrics folder (.lrc or .txt).
  String? lyricsFile;

  /// Color extracted from the cover (ARGB).
  int? seedColor;

  /// Color chosen by the user, overrides [seedColor].
  int? customColor;

  /// Visual style chosen by the user, null = global default.
  SongStyle? style;

  bool favorite;

  /// When [favorite] was last changed by hand (ms; 0 = before v1.21), so
  /// the Wi-Fi sync keeps the latest choice, also a removed favourite.
  int favoriteAt = 0;

  /// Whether [favorite] of [a] should replace the one of [b] (the newer
  /// choice wins; with no dates, a favourite is never lost).
  static bool favoriteWins(Song a, Song b) =>
      a.favorite != b.favorite &&
      (a.favoriteAt != b.favoriteAt ? a.favoriteAt > b.favoriteAt : a.favorite);

  int playCount;
  int lastPlayedAt;
  final int addedAt;

  /// "originalName|size" used to avoid importing the same file twice.
  final String? sourceKey;

  /// Per-song volume, 0.0-1.0 (multiplied by the master volume).
  double gain;
  int? year;
  String? genre;

  /// File name inside the spectrum folder (pre-computed analysis).
  String? spectrumFile;

  /// Measured loudness in dB (see [integratedLoudness]); `null` until the
  /// song has been analysed. -100 means silent.
  double? loudnessDb;

  /// Highest frequency the file really carries ("calidad real", see
  /// detectCutoff). `null` until checked, 0 when it could not be measured.
  int? cutoffHz;

  /// Bitrate the file claims, in kbps (audio files only).
  int? bitrateKbps;

  /// Description or comment from the file's tags (or written by the user).
  String? description;

  bool get isVideo =>
      videoExtensions.contains(p.extension(fileName).toLowerCase());

  String get extensionLabel =>
      p.extension(fileName).replaceFirst('.', '').toUpperCase();

  Duration get duration => Duration(milliseconds: durationMs);

  /// Color that drives the song's theme. Falls back to a stable color derived
  /// from the title so every song has its own look even without a cover.
  int get themeColor => customColor ?? autoColor;

  /// Color from the cover, or generated from the title when there is none.
  int get autoColor => seedColor ?? _hashColor(title + artist);

  static int _hashColor(String s) {
    var h = 0;
    for (final c in s.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    final hue = (h % 360).toDouble();
    return _hsvToArgb(hue, 0.65, 0.85);
  }

  static int _hsvToArgb(double h, double s, double v) {
    final c = v * s;
    final x = c * (1 - ((h / 60) % 2 - 1).abs());
    final m = v - c;
    double r = 0, g = 0, b = 0;
    if (h < 60) {
      r = c;
      g = x;
    } else if (h < 120) {
      r = x;
      g = c;
    } else if (h < 180) {
      g = c;
      b = x;
    } else if (h < 240) {
      g = x;
      b = c;
    } else if (h < 300) {
      r = x;
      b = c;
    } else {
      r = c;
      b = x;
    }
    int to255(double d) => ((d + m) * 255).round().clamp(0, 255);
    return 0xff000000 | (to255(r) << 16) | (to255(g) << 8) | to255(b);
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'fileName': fileName,
    'durationMs': durationMs,
    'coverFile': coverFile,
    'lyricsFile': lyricsFile,
    'seedColor': seedColor,
    'customColor': customColor,
    'style': style?.name,
    'favorite': favorite,
    'playCount': playCount,
    'lastPlayedAt': lastPlayedAt,
    'addedAt': addedAt,
    'sourceKey': sourceKey,
    'gain': gain,
    'year': year,
    'genre': genre,
    'spectrumFile': spectrumFile,
    'loudnessDb': loudnessDb,
    'cutoffHz': cutoffHz,
    'bitrateKbps': bitrateKbps,
    if (description != null) 'description': description,
    if (favoriteAt > 0) 'favoriteAt': favoriteAt,
  };

  factory Song.fromJson(Map<String, dynamic> j) =>
      Song(
          id: j['id'] as String,
          title: j['title'] as String? ?? '',
          artist: j['artist'] as String? ?? '',
          album: j['album'] as String? ?? '',
          fileName: j['fileName'] as String,
          durationMs: j['durationMs'] as int? ?? 0,
          coverFile: j['coverFile'] as String?,
          lyricsFile: j['lyricsFile'] as String?,
          seedColor: j['seedColor'] as int?,
          customColor: j['customColor'] as int?,
          style: SongStyle.values
              .where((s) => s.name == j['style'])
              .firstOrNull,
          favorite: j['favorite'] as bool? ?? false,
          playCount: j['playCount'] as int? ?? 0,
          lastPlayedAt: j['lastPlayedAt'] as int? ?? 0,
          addedAt: j['addedAt'] as int? ?? 0,
          sourceKey: j['sourceKey'] as String?,
          gain: ((j['gain'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
          year: j['year'] as int?,
          genre: j['genre'] as String?,
        )
        ..spectrumFile = j['spectrumFile'] as String?
        ..loudnessDb = (j['loudnessDb'] as num?)?.toDouble()
        ..cutoffHz = j['cutoffHz'] as int?
        ..bitrateKbps = j['bitrateKbps'] as int?
        ..description = j['description'] as String?
        ..favoriteAt = (j['favoriteAt'] as num?)?.toInt() ?? 0;
}

class Playlist {
  Playlist({
    required this.id,
    required this.name,
    List<String>? songIds,
    this.coverFile,
    this.updatedAt = 0,
  }) : songIds = songIds ?? [];

  final String id;
  String name;
  final List<String> songIds;
  String? coverFile;

  /// When its name or its songs last changed (ms since epoch; 0 = before
  /// v1.21). The Wi-Fi sync keeps the newer version of a list.
  int updatedAt;

  void touch() => updatedAt = DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'songIds': songIds,
    'coverFile': coverFile,
    if (updatedAt > 0) 'updatedAt': updatedAt,
  };

  factory Playlist.fromJson(Map<String, dynamic> j) => Playlist(
    id: j['id'] as String,
    name: j['name'] as String? ?? 'Lista',
    songIds: (j['songIds'] as List?)?.cast<String>() ?? [],
    coverFile: j['coverFile'] as String?,
    updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
  );
}
