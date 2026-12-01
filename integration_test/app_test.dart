// The automatic tester: the real app, on a real Android phone (an emulator)
// and on Windows and Linux, in GitHub before each version is published.
// It imports songs, plays them, goes through the main screens and checks the
// things that broke before or are new (1.19: gapless, album loudness,
// crossfade; 1.20: repeated songs, Spotify lists, living covers). Any error
// on screen fails it.
//
//   flutter test integration_test/app_test.dart -d linux \
//     --dart-define=SONDA_TEST=true
//
// SONDA_TEST gives it a library and preferences of its own (see
// lib/test_mode.dart), so it never touches the real music.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/app_state.dart';
import 'package:sonda/main.dart' as app;
import 'package:sonda/models/song.dart';
import 'package:sonda/services/library_service.dart';
import 'package:sonda/services/playlist_import.dart';
import 'package:sonda/services/sound_service.dart';
import 'package:sonda/test_mode.dart';
import 'package:sonda/ui/duplicates_screen.dart';
import 'package:sonda/ui/home_tab.dart';
import 'package:sonda/ui/settings_screen.dart';
import 'package:sonda/ui/widgets/living_cover.dart';
import 'package:sonda/ui/widgets/mini_player.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Sonda de principio a fin', (tester) async {
    expect(
      sondaTestMode,
      isTrue,
      reason: 'Hay que lanzarlo con --dart-define=SONDA_TEST=true',
    );
    await app.main(const []);
    await _pumpFor(tester, const Duration(seconds: 3));
    expect(find.text('Inicio'), findsWidgets);

    // ------------------------------------------------------------ import
    final dir = await Directory.systemTemp.createTemp('sonda-probador');
    addTearDown(() => dir.delete(recursive: true).catchError((_) => dir));
    // The album's songs are short so the test is quick, but not too short:
    // the engine reads ahead of what sounds (on the Android emulator, more
    // than 8 s), and a song read whole before the next one is queued makes
    // it stop at the end. Real songs are minutes long.
    final albumSeconds = Platform.isAndroid ? 16 : 8;
    final files = [
      await _tone(dir, 'Banda Prueba - Uno.wav', 440, albumSeconds.toDouble()),
      await _tone(dir, 'Banda Prueba - Dos.wav', 550, albumSeconds.toDouble()),
      await _tone(dir, 'Banda Prueba - Tres.wav', 660, albumSeconds.toDouble()),
      await _tone(dir, 'Otro Grupo - Suelta.wav', 330, 12),
      await _tone(dir, 'Otro Grupo - Otra.wav', 495, 12),
    ];
    final result = await library.importPaths(files);
    expect(result.added, 5, reason: 'importadas');
    await _pumpFor(tester, const Duration(seconds: 1));
    Song song(String title) =>
        library.allSongs.firstWhere((s) => s.title == title);
    final album = [song('Uno'), song('Dos'), song('Tres')];
    for (final s in album) {
      s.album = 'Disco de prueba';
      library.update(s);
    }
    expect(song('Uno').artist, 'Banda Prueba');

    // ------------------------------------- gapless: no crossfade at all
    settings.crossfadeSeconds = 0;
    final changes = <(String, Duration)>[];
    final clock = Stopwatch();
    void onSong() {
      final s = player.currentSong.value;
      if (s != null) changes.add((s.title, clock.elapsed));
    }

    player.currentSong.addListener(onSong);
    clock.start();
    await player.playSongs(album);
    await _pumpUntil(
      tester,
      () => changes.any((c) => c.$1 == 'Tres'),
      Duration(seconds: albumSeconds * 2 + 14),
    );
    final order = changes.map((c) => c.$1).toList();
    expect(order.take(3), [
      'Uno',
      'Dos',
      'Tres',
    ], reason: 'orden: $changes; motor: ${player.engineDebug}');
    final dos = changes.firstWhere((c) => c.$1 == 'Dos').$2;
    final tres = changes.firstWhere((c) => c.$1 == 'Tres').$2;
    // The next one starts right when the song ends, not later.
    expect(
      (tres - dos).inMilliseconds,
      inInclusiveRange(albumSeconds * 1000 - 700, albumSeconds * 1000 + 900),
      reason:
          'de Dos a Tres sin huecos ($changes; motor: ${player.engineDebug})',
    );
    expect(player.playing, isTrue);
    await player.pause();
    player.currentSong.removeListener(onSong);

    // ------------------------------------------- «Mezclar» in the player
    // Every press: all the songs in a new order, starting with another one.
    await player.playSongs(library.allSongs);
    final firsts = <String>{};
    for (var i = 0; i < 4; i++) {
      final before = player.currentSong.value?.id;
      await player.mixQueue();
      final queue = player.queueSongs.value;
      expect(
        queue.map((s) => s.id).toSet(),
        library.allSongs.map((s) => s.id).toSet(),
        reason: 'la mezcla tiene todas las canciones',
      );
      expect(player.currentSong.value?.id, queue.first.id);
      expect(player.currentSong.value?.id, isNot(before));
      firsts.add(queue.first.id);
    }
    expect(firsts.length, greaterThan(1), reason: 'empieza por otra cada vez');
    player.unmixQueue();
    expect(player.shuffleOn, isFalse);
    await player.pause();

    // ------------------------------- album loudness («Respetar álbumes»)
    settings.normalizeVolume = true;
    settings.normalizeAlbums = true;
    // The background analysis may measure them meanwhile: the checks use
    // whatever loudness each song has at that moment.
    for (final (t, db) in [('Uno', -10.0), ('Dos', -20.0), ('Tres', -15.0)]) {
      library.update(song(t)..loudnessDb = db);
    }
    library.update(song('Suelta')..loudnessDb = -20);
    await player.playSongs([song('Uno'), song('Dos'), song('Suelta')]);
    await player.pause();
    double own(Song s) => (-16 - s.loudnessDb!).clamp(-15.0, 12.0);
    // One correction for the whole album, its own for the loose song.
    expect(
      player.normalizationDb(song('Uno')),
      player.normalizationDb(song('Dos')),
    );
    expect(
      player.normalizationDb(song('Suelta')),
      closeTo(own(song('Suelta')), 0.01),
    );
    settings.normalizeAlbums = false;
    expect(
      player.normalizationDb(song('Uno')),
      closeTo(own(song('Uno')), 0.01),
    );
    expect(
      player.normalizationDb(song('Dos')),
      closeTo(own(song('Dos')), 0.01),
    );
    settings.normalizeAlbums = true;

    // ---------------------------------------------------- crossfade
    // Different albums mix 3 s before the end (12 s songs: at about 9 s).
    // On Windows the crossfade needs the shared sound output.
    if (!sound.exclusive) {
      settings.crossfadeSeconds = 3;
      changes.clear();
      player.currentSong.addListener(onSong);
      clock
        ..reset()
        ..start();
      await player.playSongs([song('Suelta'), song('Otra')]);
      await _pumpUntil(
        tester,
        () => changes.any((c) => c.$1 == 'Otra'),
        const Duration(seconds: 20),
      );
      final otra = changes.firstWhere((c) => c.$1 == 'Otra').$2;
      expect(
        otra.inMilliseconds,
        inInclusiveRange(7500, 10800),
        reason: 'el fundido empieza 3 s antes del final ($changes)',
      );
      player.currentSong.removeListener(onSong);
      await _pumpFor(tester, const Duration(seconds: 4));
      expect(player.playing, isTrue, reason: 'sigue sonando tras el fundido');
      await player.pause();
    }

    // A second copy of «Uno», named a bit differently (1.20: repeated songs).
    final copy = await _tone(
      dir,
      'Banda Prueba - Uno (Remastered).wav',
      440,
      albumSeconds.toDouble(), // the same length, as a real copy
    );
    expect((await library.importPaths([copy])).added, 1);

    // ------------------------------------------------- the main screens
    for (final tab in ['Canciones', 'Listas', 'Inicio']) {
      await tester.tap(find.text(tab).last);
      await _pumpFor(tester, const Duration(seconds: 2));
    }
    // On a small phone the newest songs are further down the page.
    final home = find
        .descendant(of: find.byType(HomeTab), matching: find.byType(Scrollable))
        .first;
    for (var i = 0; i < 20 && find.text('Uno').evaluate().isEmpty; i++) {
      await tester.drag(home, const Offset(0, -200));
      await _pumpFor(tester, const Duration(milliseconds: 300));
    }
    expect(find.text('Uno'), findsWidgets, reason: 'Inicio muestra lo último');

    await tester.tap(find.text('Ajustes').last);
    await _pumpFor(tester, const Duration(seconds: 2));
    final highRes = find.text('Vídeo de fondo en alta resolución');
    await tester.scrollUntilVisible(
      highRes,
      300,
      scrollable: find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await _pumpFor(tester, const Duration(milliseconds: 500));
    final before = settings.backdropHighRes;
    await tester.tap(highRes);
    await _pumpFor(tester, const Duration(seconds: 1));
    expect(settings.backdropHighRes, !before, reason: 'el interruptor cambia');
    settings.backdropHighRes = before;

    // Repeated songs: found, and joined keeping the plays and the lists.
    final copies = library.allSongs.where((s) => s.title.startsWith('Uno'));
    expect(copies, hasLength(2));
    final inList = library.createPlaylist('Repetidas', [
      for (final s in copies) s.id,
    ]);
    final repeated = find.text('Buscar canciones repetidas');
    await tester.scrollUntilVisible(
      repeated,
      300,
      scrollable: find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(repeated);
    await _pumpFor(tester, const Duration(seconds: 2));
    expect(find.byType(DuplicatesScreen), findsOneWidget);
    await tester.tap(find.text('Juntar'));
    await _pumpFor(tester, const Duration(seconds: 2));
    expect(find.text('No hay canciones repetidas'), findsOneWidget);
    final kept = library.allSongs.where((s) => s.title.startsWith('Uno'));
    expect(kept, hasLength(1), reason: 'queda una copia');
    expect(inList.songIds, [kept.single.id], reason: 'la lista la conserva');
    await tester.pageBack();
    await _pumpFor(tester, const Duration(seconds: 1));

    // Playlists from Spotify: the screen opens and the songs are matched.
    await tester.tap(find.text('Listas').last);
    await _pumpFor(tester, const Duration(seconds: 1));
    await tester.tap(find.byTooltip('Traer listas de Spotify'));
    await _pumpFor(tester, const Duration(seconds: 2));
    expect(find.text('Elegir archivo'), findsOneWidget);
    await tester.pageBack();
    await _pumpFor(tester, const Duration(seconds: 1));
    final spotify = parseSpotifyJson(
      '{"playlists":[{"name":"De Spotify","items":['
      '{"track":{"trackName":"Dos - Remastered 2011","artistName":"Banda Prueba"}},'
      '{"track":{"trackName":"No la tengo","artistName":"Nadie"}}]}]}',
    ).single;
    final matched = matchTracks(
      spotify.tracks,
      library.allSongs,
      unknownArtist: LibraryService.unknownArtist,
    );
    expect(matched.map((s) => s?.title), ['Dos', null]);

    // ------------------------------------------- the player screen
    await tester.tap(find.text('Inicio').last);
    await _pumpFor(tester, const Duration(seconds: 1));
    await player.playSongs([song('Suelta')]);
    await _pumpFor(tester, const Duration(seconds: 2));
    expect(player.position, greaterThan(Duration.zero), reason: 'avanza');
    // The player screen with its living cover (1.20).
    openNowPlaying(tester.element(find.text('Inicio').last));
    await _pumpFor(tester, const Duration(seconds: 3));
    expect(find.byType(LivingCover), findsOneWidget);
    await player.pause();
    await _pumpFor(tester, const Duration(seconds: 1));
    Navigator.of(tester.element(find.byType(LivingCover))).pop();
    await _pumpFor(tester, const Duration(seconds: 1));

    // Everything is saved to disk without stopping the screen.
    await library.saveNow();
    final index = File(p.join(library.root.path, 'library.json'));
    expect(await index.exists(), isTrue);
    expect(await index.length(), greaterThan(100));
  });
}

/// Lets the app run for [d] (animations never settle, so no pumpAndSettle).
Future<void> _pumpFor(WidgetTester tester, Duration d) async {
  final end = DateTime.now().add(d);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done,
  Duration timeout,
) async {
  final end = DateTime.now().add(timeout);
  while (!done() && DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A WAV file with a plain tone (Sonda imports WAV like any other song).
Future<String> _tone(Directory dir, String name, double hz, double secs) async {
  const rate = 44100;
  final n = (secs * rate).round();
  final data = Float32List(n * 2);
  for (var i = 0; i < n; i++) {
    final v = 0.3 * sin(2 * pi * hz * i / rate);
    data[i] = v; // one channel after the other
    data[n + i] = v;
  }
  final path = p.join(dir.path, name);
  await File(path).writeAsBytes(SoundService.floatWav(data, 2, rate));
  return path;
}
