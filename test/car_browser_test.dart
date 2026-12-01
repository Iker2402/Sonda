import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonda/models/song.dart';
import 'package:sonda/services/car_browser.dart';
import 'package:sonda/services/library_service.dart';
import 'package:sonda/services/settings_service.dart';

Future<LibraryService> libraryAt(Directory dir) async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsService();
  await settings.load();
  final lib = LibraryService(settings);
  lib.root = Directory(p.join(dir.path, 'Biblioteca'));
  lib.musicDir = Directory(p.join(lib.root.path, 'musica'));
  lib.coversDir = Directory(p.join(lib.root.path, 'portadas'));
  lib.lyricsDir = Directory(p.join(lib.root.path, 'letras'));
  lib.spectrumDir = Directory(p.join(lib.root.path, 'espectros'));
  lib.tempDir = Directory(p.join(lib.root.path, 'tmp'));
  for (final d in [
    lib.musicDir,
    lib.coversDir,
    lib.lyricsDir,
    lib.spectrumDir,
    lib.tempDir,
  ]) {
    await d.create(recursive: true);
  }
  return lib;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late LibraryService lib;
  late CarBrowser car;

  Future<Song> add(
    String id,
    String title,
    String artist,
    String album, {
    int addedAt = 1,
    bool favorite = false,
    String? cover,
  }) async {
    final s = Song(
      id: id,
      title: title,
      artist: artist,
      album: album,
      fileName: '$id.mp3',
      addedAt: addedAt,
      favorite: favorite,
      coverFile: cover,
      durationMs: 180000,
    );
    await File(lib.musicPath(s)).writeAsBytes([1, 2, 3]);
    lib.addRestored(s);
    return s;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sonda-coche');
    lib = await libraryAt(dir);
    car = CarBrowser(lib);
    await add('a1', 'Uno', 'Banda', 'Disco', addedAt: 1, cover: 'a1.jpg');
    await add('a2', 'Dos', 'Banda', 'Disco', addedAt: 2, favorite: true);
    await add('b1', 'Canción suelta', 'Otra Artista', '', addedAt: 3);
    lib.createPlaylist('Para el coche', ['b1', 'a1']);
  });

  tearDown(() => dir.delete(recursive: true));

  test('the root has four tabs', () {
    final root = car.children(AudioService.browsableRootId);
    expect(root.map((m) => m.title), [
      'Inicio',
      'Listas',
      'Artistas',
      'Álbumes',
    ]);
    expect(root.every((m) => m.playable == false), isTrue);
  });

  test('a song plays with the rest of its folder', () {
    final artists = car.children('artistas');
    expect(artists.map((m) => m.title), ['Banda', 'Otra Artista']);
    // The artist shows the cover of one of its songs, served to the car.
    expect(
      artists.first.artUri.toString(),
      'content://com.iker.sonda.portadas/a1.jpg',
    );
    final songs = car.children(artists.first.id);
    expect(songs.map((m) => m.title), ['Uno', 'Dos']);
    expect(songs.every((m) => m.playable == true), isTrue);

    final play = car.toPlay(songs[1].id)!;
    expect(play.songs.map((s) => s.id), ['a1', 'a2']);
    expect(play.start, 1);
    expect(car.item(songs[1].id)?.title, 'Dos');
  });

  test('lists, favourites and mix all', () {
    final lists = car.children('listas');
    expect(lists.single.title, 'Para el coche');
    final inList = car.children(lists.single.id);
    expect(inList.map((m) => m.title), ['Canción suelta', 'Uno']);

    final home = car.children('inicio');
    expect(home.first.id, 'mezclar');
    expect(home.first.playable, isTrue);
    expect(car.children('fav').single.title, 'Dos');

    final mix = car.toPlay('mezclar')!;
    expect(mix.shuffle, isTrue);
    expect(mix.songs.length, 3);
    // Albums without a name are left out of Álbumes.
    expect(car.children('albumes').map((m) => m.title), ['Disco']);
  });

  test('voice: by artist, list, song, or everything', () {
    expect(car.fromVoice('banda')!.songs.map((s) => s.id), ['a1', 'a2']);
    expect(car.fromVoice('para el coche')!.songs.first.id, 'b1');
    expect(car.fromVoice('cancion suelta')!.songs.single.id, 'b1');
    expect(car.fromVoice('')!.shuffle, isTrue);
    expect(car.fromVoice('nada de esto'), isNull);
    expect(car.search('dos').single.title, 'Dos');
  });

  test('what to resume when the car starts', () async {
    final now = lib.byId('a2');
    final recent = car.children(AudioService.recentRootId, current: now);
    expect(recent.single.title, 'Dos');
    expect(car.children(AudioService.recentRootId), isEmpty);
  });
}
