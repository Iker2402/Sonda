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

/// A device's sync id and pairs, kept in memory (the two test devices
/// share one SharedPreferences, so they cannot use the settings).
class MemoryStore implements SyncStore {
  MemoryStore(this.syncDeviceId);
  @override
  final String syncDeviceId;
  @override
  List<SyncPair> syncPairs = [];
  @override
  bool autoSync = true;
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
        MemoryStore('a'),
        httpPort: 48800,
        discoveryPort: 48801,
      );
      final syncB = SyncService(
        b,
        BackupService(b),
        MemoryStore('b'),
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
      // A's a1 is B's 'other': the list keeps it under B's id.
      expect(b.playlists.single.songIds, ['other', 'a2']);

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

  test(
    'after one sync with the code, the two sync by themselves with no code',
    () async {
      final base = await Directory.systemTemp.createTemp('sonda-auto');
      addTearDown(() => base.delete(recursive: true));
      final a = await libraryAt(Directory(p.join(base.path, 'a')));
      final b = await libraryAt(Directory(p.join(base.path, 'b')));
      final a1 = await fakeSong(a, 'a1');
      final a2 = await fakeSong(a, 'a2', favorite: true);
      a.createPlaylist('Viaje', [a1.id, a2.id]);

      final storeA = MemoryStore('aaaa');
      final storeB = MemoryStore('bbbb');
      final syncA = SyncService(
        a,
        BackupService(a),
        storeA,
        httpPort: 48820,
        discoveryPort: 48821,
      );
      final syncB = SyncService(
        b,
        BackupService(b),
        storeB,
        httpPort: 48830,
        discoveryPort: 48831,
      );
      final newsA = <String>[];
      final newsB = <String>[];
      syncA.onAutoNews = newsA.add;
      syncB.onAutoNews = newsB.add;
      addTearDown(syncA.dispose);
      addTearDown(syncB.dispose);
      final peerA = SyncPeer(name: 'A', address: '127.0.0.1', port: 48820);
      final peerB = SyncPeer(
        name: 'B',
        address: '127.0.0.1',
        port: 48830,
        id: 'bbbb',
      );

      // 1. The first time, by code: it also pairs them.
      await syncA.start();
      await syncB.start();
      final oldCode = syncA.code;
      await syncB.syncWith(peerA, oldCode);
      expect(storeA.syncPairs.single.id, 'bbbb');
      expect(storeB.syncPairs.single.id, 'aaaa');
      expect(storeA.syncPairs.single.key, storeB.syncPairs.single.key);
      expect(storeA.syncPairs.single.key.length, greaterThanOrEqualTo(32));
      expect(b.count, 2);

      // 2. Screens closed: no code any more, but the automatic sync keeps
      // both listening.
      await syncA.stop();
      await syncB.stop();
      await syncA.setAutoWanted(true);
      await syncB.setAutoWanted(true);
      expect(syncA.code, isEmpty);
      expect(syncA.running, isTrue);
      expect(syncB.running, isTrue);
      await expectLater(
        syncB.syncWith(peerA, oldCode),
        throwsA(isA<SyncException>()),
      );

      // 3. Changes on B: a new song, a2 no longer favourite, a1 out of the
      // list. A (lower id) sees B and syncs by itself.
      await fakeSong(b, 'b1', bytes: 4000);
      final a2OnB = b.byId('a2')!;
      b.toggleFavorite(a2OnB);
      final viajeB = b.playlists.single;
      b.removeFromPlaylist(viajeB, 'a1');
      // B (higher id) never starts.
      syncB.seen(
        name: 'A',
        address: '127.0.0.1',
        port: 48820,
        id: 'aaaa',
        stamp: syncA.stamp(),
      );
      expect(syncB.autoRun, isNull);
      syncA.seen(
        name: 'B',
        address: '127.0.0.1',
        port: 48830,
        id: 'bbbb',
        stamp: syncB.stamp(),
      );
      expect(syncA.autoRun, isNotNull);
      await syncA.autoRun;
      expect(a.byId('b1'), isNotNull);
      expect(a.byId('a2')!.favorite, isFalse);
      expect(a.playlists.single.songIds, ['a2']);
      expect(newsA.single, contains('1 canción recibida'));
      expect(newsB.single, contains('1 canción enviada'));

      // 4. What one side deletes never comes back to it, and the other side
      // keeps it.
      await a.delete(a.byId('b1')!);
      await b.delete(b.byId('a1')!);
      await syncA.syncNow(peerB);
      expect(a.byId('b1'), isNull);
      expect(b.byId('b1'), isNotNull);
      expect(b.byId('a1'), isNull);
      expect(a.byId('a1'), isNotNull);
      // A new list on A arrives; one deleted on B does not come back.
      final party = a.createPlaylist('Fiesta', ['a2']);
      await syncA.syncNow(peerB);
      expect(b.playlists.map((x) => x.name), contains('Fiesta'));
      b.deletePlaylist(b.playlists.firstWhere((x) => x.id == party.id));
      await syncA.syncNow(peerB);
      expect(b.playlists.map((x) => x.name), isNot(contains('Fiesta')));
      expect(a.playlists.map((x) => x.name), contains('Fiesta'));

      // 5. B forgets A: A cannot come in any more and forgets B too.
      await syncB.forget('aaaa');
      await syncB.start();
      await expectLater(syncA.syncNow(peerB), throwsA(isA<SyncException>()));
      expect(storeA.syncPairs, isEmpty);
      expect(a.tempDir.listSync(), isEmpty);
      expect(b.tempDir.listSync(), isEmpty);
    },
  );

  test('lists: the last change wins, songs the winner lacks stay', () {
    Playlist pl(List<String> ids, int at, [String name = 'L']) =>
        Playlist(id: 'l', name: name, songIds: ids, updatedAt: at);
    bool all(String _) => true;
    // They took 'x' out later and have it: it goes.
    var m = SyncService.mergePlaylists(
      pl(['x', 'y'], 1),
      pl(['y'], 2),
      iHave: all,
      theyHave: all,
    );
    expect(m.songIds, ['y']);
    expect(m.updatedAt, 2);
    // They changed it later but do not have my song 'z': it stays.
    m = SyncService.mergePlaylists(
      pl(['y', 'z'], 1),
      pl(['y'], 2),
      iHave: all,
      theyHave: (id) => id != 'z',
    );
    expect(m.songIds, ['y', 'z']);
    // Mine is newer: my order and name.
    m = SyncService.mergePlaylists(
      pl(['b', 'a'], 3, 'Nueva'),
      pl(['a', 'b', 'c'], 2),
      iHave: (id) => id != 'c',
      theyHave: all,
    );
    expect(m.songIds, ['b', 'a', 'c']);
    expect(m.name, 'Nueva');
    // No date (before 1.21): joined.
    m = SyncService.mergePlaylists(
      pl(['a'], 0),
      pl(['b'], 5),
      iHave: all,
      theyHave: all,
    );
    expect(m.songIds, ['a', 'b']);
    expect(m.updatedAt, 5);
  });

  test('the favourite chosen last wins; with no dates it is never lost', () {
    Song song(bool fav, int at) => Song(
      id: 's',
      title: 't',
      artist: 'a',
      album: '',
      fileName: 's.mp3',
      addedAt: 1,
      favorite: fav,
    )..favoriteAt = at;
    expect(Song.favoriteWins(song(false, 5), song(true, 2)), isTrue);
    expect(Song.favoriteWins(song(true, 2), song(false, 5)), isFalse);
    expect(Song.favoriteWins(song(true, 0), song(false, 0)), isTrue);
    expect(Song.favoriteWins(song(false, 0), song(true, 0)), isFalse);
    expect(Song.favoriteWins(song(true, 3), song(true, 1)), isFalse);
  });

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
