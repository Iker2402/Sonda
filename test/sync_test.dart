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
import 'package:sonda/services/sync_service.dart';
import 'package:sonda/services/whisper_service.dart';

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
  bool lyrics = false,
  bool favorite = false,
  int bytes = 3000,
}) async {
  final song = Song(
    id: id,
    title: 'Canción $id',
    artist: 'Artista',
    album: '',
    fileName: '$id.mp3',
    addedAt: 1,
    sourceKey: '$id.mp3|$bytes',
    favorite: favorite,
  );
  await File(lib.musicPath(song)).writeAsBytes(Uint8List(bytes));
  song.spectrumFile = '$id.spec';
  await File(p.join(lib.spectrumDir.path, song.spectrumFile!))
      .writeAsBytes(analyzePcm(Int16List(8000), sampleRate: 8000).encode());
  song.loudnessDb = SpectrumData.silentDb;
  if (lyrics) {
    song.lyricsFile = '$id.lrc';
    await File(p.join(lib.lyricsDir.path, song.lyricsFile!))
        .writeAsString('[00:01.00]Letra de $id');
  }
  lib.addRestored(song);
  return song;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test blocks HttpClient by default; this test talks to itself.
  setUp(() => HttpOverrides.global = null);

  test(
    'two devices end up with the union of songs, lyrics and playlists',
    () async {
      final base = await Directory.systemTemp.createTemp('sonda-sync');
      addTearDown(() => base.delete(recursive: true));
      final a = await libraryAt(Directory(p.join(base.path, 'a')));
      final b = await libraryAt(Directory(p.join(base.path, 'b')));

      // A: two songs, one with lyrics, and a playlist. B: one other song plus
      // a copy of A's first song (same original file, different id) that B
      // marked as favourite.
      final a1 = await fakeSong(a, 'a1', lyrics: true);
      final a2 = await fakeSong(a, 'a2');
      a.createPlaylist('Viaje', [a1.id, a2.id]);
      await fakeSong(b, 'b1', favorite: true, bytes: 5000);
      final bCopyOfA1 = Song(
        id: 'other',
        title: 'Copia',
        artist: 'Artista',
        album: '',
        fileName: 'other.mp3',
        addedAt: 1,
        sourceKey: 'a1.mp3|3000',
        favorite: true,
      );
      await File(b.musicPath(bCopyOfA1)).writeAsBytes(Uint8List(3000));
      bCopyOfA1.spectrumFile = 'other.spec';
      await File(p.join(b.spectrumDir.path, 'other.spec'))
          .writeAsBytes(analyzePcm(Int16List(8000), sampleRate: 8000).encode());
      bCopyOfA1.loudnessDb = SpectrumData.silentDb;
      b.addRestored(bCopyOfA1);

      final syncA = SyncService(
        a,
        BackupService(a),
        httpPort: 48800,
        discoveryPort: 48801,
      );
      final syncB = SyncService(
        b,
        BackupService(b),
        httpPort: 48810,
        discoveryPort: 48811,
      );
      await syncA.start();
      await syncB.start();
      addTearDown(syncA.stop);
      addTearDown(syncB.stop);
      expect(syncA.running, isTrue);
      expect(syncA.code.length, 6);

      final peerA = SyncPeer(name: 'A', address: '127.0.0.1', port: 48800);
      await expectLater(
        syncB.syncWith(peerA, '000000'),
        throwsA(isA<SyncException>()),
      );

      final summary = await syncB.syncWith(peerA, syncA.code);
      expect(summary.received, 1); // a2 (a1 is already there as 'other')
      expect(summary.sent, 1); // b1
      expect(summary.playlists, 1);
      expect(summary.failed, 0);

      // B got a2, kept 'other' instead of duplicating a1, and picked up A's
      // lyrics for it.
      expect(b.count, 3);
      expect(b.byId('a2'), isNotNull);
      expect(b.byId('a1'), isNull);
      expect(await b.readLyrics(b.byId('other')!), contains('Letra de a1'));
      expect(File(b.musicPath(b.byId('a2')!)).lengthSync(), 3000);
      expect(b.playlists.single.name, 'Viaje');
      expect(b.playlists.single.songIds, ['a2']);

      // A got b1 (favourite kept) and its own a1 became favourite because B's
      // copy was. Nothing was deleted.
      expect(a.count, 3);
      expect(a.byId('b1')!.favorite, isTrue);
      expect(File(a.musicPath(a.byId('b1')!)).lengthSync(), 5000);
      expect(a.byId('a1')!.favorite, isTrue);
      expect(a.playlists.single.songIds, ['a1', 'a2']);

      // A second pass changes nothing.
      final again = await syncB.syncWith(peerA, syncA.code);
      expect(again.received + again.sent + again.playlists, 0);
      expect(a.tempDir.listSync(), isEmpty);
      expect(b.tempDir.listSync(), isEmpty);
    },
  );

  test('whisper LRC output is cleaned', () {
    const raw = '''
[by:whisper.cpp]
[00:00.00] [Música]
[00:03.50]  Hola, ¿qué tal?
[00:07.20](música)
[00:09.00]Segunda línea
''';
    expect(
      WhisperService.cleanLrc(raw),
      '[00:00.00]\n[00:03.50]Hola, ¿qué tal?\n[00:07.20]\n[00:09.00]Segunda línea',
    );
  });
}
