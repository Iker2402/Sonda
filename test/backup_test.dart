import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonda/models/song.dart';
import 'package:sonda/services/backup_service.dart';
import 'package:sonda/services/library_service.dart';
import 'package:sonda/services/settings_service.dart';
import 'package:sonda/services/spectrum.dart';

/// A library rooted in [dir] without touching path_provider.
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

Future<Song> fakeSong(
  LibraryService lib,
  String id, {
  bool withExtras = true,
  String? sourceKey,
}) async {
  final song = Song(
    id: id,
    title: 'Canción $id',
    artist: 'Artista',
    album: 'Álbum',
    fileName: '$id.mp3',
    addedAt: 1,
    sourceKey: sourceKey,
  );
  await File(lib.musicPath(song)).writeAsBytes(List.filled(2048, 0x55));
  // A pre-analysed song so nothing needs the media engine in tests.
  song.spectrumFile = '$id.spec';
  final spec = analyzePcm(Int16List(8000), sampleRate: 8000);
  await File(p.join(lib.spectrumDir.path, song.spectrumFile!))
      .writeAsBytes(spec.encode());
  song.loudnessDb = SpectrumData.silentDb;
  if (withExtras) {
    song.coverFile = '$id.jpg';
    await File(p.join(lib.coversDir.path, song.coverFile!))
        .writeAsBytes([1, 2, 3]);
    song.lyricsFile = '$id.lrc';
    await File(p.join(lib.lyricsDir.path, song.lyricsFile!))
        .writeAsString('[00:01.00]Hola\n[00:02.00]Mundo');
  }
  lib.addRestored(song);
  return song;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('export then restore moves every song, file and playlist', () async {
    final base = await Directory.systemTemp.createTemp('sonda-backup');
    addTearDown(() => base.delete(recursive: true));

    final a = await libraryAt(Directory(p.join(base.path, 'a')));
    final s1 = await fakeSong(a, 's1', sourceKey: 'uno.mp3|2048');
    final s2 = await fakeSong(a, 's2', withExtras: false);
    s2.favorite = true;
    a.update(s2);
    final pl = a.createPlaylist('Fiesta', [s1.id, s2.id]);

    final zip = p.join(base.path, 'copia.zip');
    await BackupService(a).exportTo(zip);
    expect(File(zip).existsSync(), isTrue);

    final b = await libraryAt(Directory(p.join(base.path, 'b')));
    // One song is already on the second device, under another id but with
    // the same original file: it must not be duplicated.
    await fakeSong(b, 'other', withExtras: false, sourceKey: 'uno.mp3|2048');

    final r = await BackupService(b).restoreFromZip(zip);
    expect(r.added, 1);
    expect(r.alreadyThere, 1);
    expect(r.failed, 0);
    expect(r.playlists, 1);

    final restored = b.byId('s2')!;
    expect(restored.favorite, isTrue);
    expect(File(b.musicPath(restored)).lengthSync(), 2048);
    expect(b.byId('s1'), isNull);
    expect(b.playlists.single.name, 'Fiesta');
    expect(b.playlists.single.id, pl.id);
    // The playlist only keeps the ids that exist on this device.
    expect(b.playlists.single.songIds, ['s2']);

    // Restoring the same copy again changes nothing.
    final again = await BackupService(b).restoreFromZip(zip);
    expect(again.added, 0);
    expect(again.alreadyThere, 2);
    expect(b.count, 2);
    expect(b.tempDir.listSync(), isEmpty);

    final index = jsonDecode(
      File(p.join(b.root.path, 'library.json')).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect((index['songs'] as List).length, 2);
  });

  test('extras travel with the song', () async {
    final base = await Directory.systemTemp.createTemp('sonda-backup');
    addTearDown(() => base.delete(recursive: true));
    final a = await libraryAt(Directory(p.join(base.path, 'a')));
    await fakeSong(a, 'x');
    final zip = p.join(base.path, 'copia.zip');
    await BackupService(a).exportTo(zip);

    final b = await libraryAt(Directory(p.join(base.path, 'b')));
    await BackupService(b).restoreFromZip(zip);
    final x = b.byId('x')!;
    expect(File(b.coverPath(x)!).existsSync(), isTrue);
    expect(await b.readLyrics(x), contains('Mundo'));
    expect(File(b.spectrumPath(x)!).existsSync(), isTrue);
    expect(x.loudnessDb, SpectrumData.silentDb);
    expect(b.pendingAnalysis, 0);
  });

  test('a zip that is not a Sonda copy is rejected', () async {
    final base = await Directory.systemTemp.createTemp('sonda-backup');
    addTearDown(() => base.delete(recursive: true));
    final b = await libraryAt(Directory(p.join(base.path, 'b')));
    final zip = p.join(base.path, 'otro.zip');
    // Minimal empty zip (end of central directory record only).
    await File(zip).writeAsBytes([
      0x50,
      0x4b,
      0x05,
      0x06,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0, //
    ]);
    await expectLater(
      BackupService(b).restoreFromZip(zip),
      throwsA(isA<FormatException>()),
    );
  });
}
