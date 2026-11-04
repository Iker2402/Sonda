import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/models/song.dart';
import 'package:sonda/services/playlist_import.dart';

const _unknown = 'Artista desconocido';

Song _song(String id, String title, String artist, {String album = ''}) =>
    Song(
      id: id,
      title: title,
      artist: artist,
      album: album,
      fileName: '$id.mp3',
      addedAt: 0,
    );

const _spotifyJson = '''
{
  "playlists": [
    {
      "name": "Para correr",
      "lastModifiedDate": "2026-10-01",
      "items": [
        {"track": {"trackName": "Bohemian Rhapsody - Remastered 2011", "artistName": "Queen", "albumName": "A Night at the Opera", "trackUri": "spotify:track:1"}, "episode": null, "localTrack": null},
        {"track": null, "episode": {"episodeName": "Un pódcast"}, "localTrack": null},
        {"track": null, "episode": null, "localTrack": {"uri": "spotify:local:Grupo+Local:Disco:Canci%C3%B3n+M%C3%ADa:200"}},
        {"track": {"trackName": "Despacito (feat. Daddy Yankee)", "artistName": "Luis Fonsi", "albumName": "VIDA"}}
      ]
    },
    {"name": "Vacía", "items": []}
  ]
}
''';

void main() {
  test('Spotify data: playlists, own files and no podcasts', () {
    final lists = parseSpotifyJson(_spotifyJson);
    expect(lists, hasLength(1));
    final pl = lists.single;
    expect(pl.name, 'Para correr');
    expect(pl.tracks.map((t) => t.title), [
      'Bohemian Rhapsody - Remastered 2011',
      'Canción Mía',
      'Despacito (feat. Daddy Yankee)',
    ]);
    expect(pl.tracks[1].artist, 'Grupo Local');
  });

  test('Spotify liked songs', () {
    final lists = parseSpotifyJson(
      '{"tracks": [{"artist": "Queen", "album": "X", "track": "Hola", "uri": "u"}]}',
    );
    expect(lists.single.name, 'Me gusta de Spotify');
    expect(lists.single.tracks.single.title, 'Hola');
  });

  test('Exportify CSV with quoted commas', () {
    const csv =
        '"Track URI","Track Name","Artist URI(s)","Artist Name(s)","Album Name"\n'
        '"spotify:track:1","Hola, adiós","spotify:artist:1","Ana, Bea","Disco"\n'
        '"spotify:track:2","Dos ""comillas""","spotify:artist:2","Carla","Otro"\r\n';
    final lists = parsePlaylistCsv(csv, fallbackName: 'Mi lista');
    expect(lists.single.name, 'Mi lista');
    final t = lists.single.tracks;
    expect(t.map((e) => e.title), ['Hola, adiós', 'Dos "comillas"']);
    expect(t.first.artist, 'Ana, Bea');
    expect(t.first.album, 'Disco');
  });

  test('TuneMyMusic CSV with a playlist column and semicolons', () {
    const csv =
        'Track name;Artist name;Album;Playlist name;Type\n'
        'Uno;A;X;Lista 1;Playlist\n'
        'Dos;B;Y;Lista 2;Playlist\n'
        'Tres;C;Z;Lista 1;Playlist\n';
    final lists = parsePlaylistCsv(csv, fallbackName: 'x');
    expect(lists.map((l) => l.name), ['Lista 1', 'Lista 2']);
    expect(lists.first.tracks.map((t) => t.title), ['Uno', 'Tres']);
  });

  test('the Spotify zip as it arrives', () {
    final archive = Archive()
      ..add(
        ArchiveFile.bytes(
          'Spotify Account Data/Playlist1.json',
          utf8.encode(_spotifyJson),
        ),
      )
      ..add(ArchiveFile.bytes('Spotify Account Data/Userdata.json', [1, 2]));
    final zip = Uint8List.fromList(ZipEncoder().encode(archive));
    final lists = readPlaylistBytes('my_spotify_data.zip', zip);
    expect(lists.single.name, 'Para correr');
  });

  test('matches the songs in the library', () {
    final songs = [
      _song('q', 'Bohemian Rhapsody', 'Queen'),
      _song('d', 'Despacito', 'Luis Fonsi & Daddy Yankee'),
      _song('m', 'Canción mía', _unknown),
      _song('o', 'Bohemian Rhapsody', 'Panic! At The Disco'),
    ];
    final pl = parseSpotifyJson(_spotifyJson).single;
    final m = matchTracks(pl.tracks, songs, unknownArtist: _unknown);
    expect(m.map((s) => s?.id), ['q', 'm', 'd']);

    final none = matchTracks(
      const [ImportedTrack('Bohemian Rhapsody', 'Otro grupo')],
      songs,
      unknownArtist: _unknown,
    );
    expect(none.single, isNull);
  });
}
