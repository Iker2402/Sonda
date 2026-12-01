// The videos must be seen, not only decoded: this tester plays a video that
// flashes green and magenta and looks at the real screen (screen_grab.dart)
// in each place a video is shown: the background (normal and high
// resolution), the living cover of the player and the full-screen video.
// Where the picture does not change colour, the video is not on screen.
//
//   flutter test integration_test/video_test.dart -d windows \
//     --dart-define=SONDA_TEST=true
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonda/app_state.dart';
import 'package:sonda/main.dart' as app;
import 'package:sonda/services/video_backend.dart';
import 'package:sonda/test_mode.dart';
import 'package:sonda/ui/video_screen.dart';
import 'package:sonda/ui/widgets/living_cover.dart';
import 'package:sonda/ui/widgets/mini_player.dart';

import 'parpadeo_video.dart';
import 'screen_grab.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Los vídeos se ven', (tester) async {
    expect(
      sondaTestMode,
      isTrue,
      reason: 'Falta --dart-define=SONDA_TEST=true',
    );
    await app.main(const []);
    await _pumpFor(tester, const Duration(seconds: 3));

    // Everything that shows a video, on (the light mode hides them).
    settings.liteMode = 'off';
    settings.animatedBackground = true;
    settings.livingCovers = true;
    settings.backdropHighRes = false;

    final dir = await Directory.systemTemp.createTemp('sonda-video');
    addTearDown(() => dir.delete(recursive: true).catchError((_) => dir));
    final file = File(p.join(dir.path, 'Prueba - Parpadeo.mp4'));
    await file.writeAsBytes(base64Decode(parpadeoMp4));
    expect((await library.importPaths([file.path])).added, 1);
    final song = library.allSongs.firstWhere((s) => s.isVideo);

    final grab = await ScreenGrab.create(binding);
    await tester.pump();
    final report = <String>['captura: ${grab?.runtimeType ?? 'ninguna'}'];
    final failed = <String>[];
    ui.Rect window() => ui.Offset.zero & tester.view.physicalSize;
    ui.Rect widgetArea(Finder f, double keep) {
      final r = tester.getRect(f);
      final dpr = tester.view.devicePixelRatio;
      final px = ui.Rect.fromLTRB(
        r.left * dpr,
        r.top * dpr,
        r.right * dpr,
        r.bottom * dpr,
      );
      return ui.Rect.fromCenter(
        center: px.center,
        width: px.width * keep,
        height: px.height * keep,
      );
    }

    // Irregular pauses, so the looks never fall in step with the flashing.
    const gaps = [130, 270, 90, 410, 200, 330, 150, 60, 240, 380, 110, 300];
    Future<void> look(
      String what,
      ui.Rect Function() area, {
      required double need,
    }) async {
      final values = <double>[];
      final colours = <String>[];
      for (var i = 0; i < 16; i++) {
        await _pumpFor(tester, Duration(milliseconds: gaps[i % gaps.length]));
        final s = await grab?.sample(area());
        if (s == null) continue;
        values.add(s.greenness);
        colours.add('$s');
      }
      final swing = values.length < 4
          ? double.nan
          : values.reduce(max) - values.reduce(min);
      final engines = VideoBackend.alive.map((b) => b.debugState).join(' | ');
      final line =
          '$what: cambio de color ${swing.isNaN ? '-' : swing.round()} '
          '(hace falta $need) · motores: ${engines.isEmpty ? 'ninguno' : engines}'
          ' · colores: ${colours.join(' ')}';
      debugPrint('VÍDEO $line');
      report.add(line);
      final playing = VideoBackend.alive.any(
        (b) => b.playing && b.position > Duration.zero,
      );
      if (grab != null ? !(swing >= need) : !playing) failed.add(what);
    }

    Future<void> fromTheStart() async {
      await player.seek(Duration.zero);
      if (!player.playing) await player.play();
    }

    // -------------------------------- the background behind the menus
    await player.playSongs([song]);
    await _pumpFor(tester, const Duration(seconds: 3));
    expect(player.playing, isTrue, reason: 'el vídeo suena');
    await look('Fondo', window, need: 12);

    settings.backdropHighRes = true;
    await fromTheStart();
    await _pumpFor(tester, const Duration(seconds: 3));
    await look('Fondo en alta resolución', window, need: 12);
    settings.backdropHighRes = false;

    // --------------------------------------- the player's living cover
    await fromTheStart();
    openNowPlaying(tester.element(find.text('Inicio').last));
    await _pumpFor(tester, const Duration(seconds: 4));
    expect(find.byType(LivingCover), findsOneWidget);
    // On the phone the living cover keeps the still picture (1.22.2).
    if (!Platform.isAndroid) {
      await look(
        'Portada viva',
        () => widgetArea(find.byType(LivingCover), 0.7),
        need: 40,
      );
    }
    Navigator.of(tester.element(find.byType(LivingCover))).pop();
    await _pumpFor(tester, const Duration(seconds: 1));

    // ---------------------------------------------- full-screen video
    await fromTheStart();
    await _pumpFor(tester, const Duration(milliseconds: 500));
    final context = tester.element(find.text('Inicio').last);
    // Not awaited: it returns when the video screen closes.
    openVideo(context, song).ignore();
    await _pumpFor(tester, const Duration(seconds: 3));
    expect(find.byType(VideoScreen), findsOneWidget);
    await look(
      'Vídeo a pantalla completa',
      () => widgetArea(find.byType(VideoScreen), 0.5),
      need: 60,
    );
    if (find.byType(VideoScreen).evaluate().isNotEmpty) {
      Navigator.of(tester.element(find.byType(VideoScreen))).pop();
      await _pumpFor(tester, const Duration(seconds: 1));
    }
    await player.pause();

    debugPrint('VÍDEO informe:\n${report.join('\n')}');
    expect(
      failed,
      isEmpty,
      reason:
          'No se ve el vídeo en: ${failed.join(', ')}\n${report.join('\n')}',
    );
  });
}

/// Lets the app run for [d] (animations never settle, so no pumpAndSettle).
Future<void> _pumpFor(WidgetTester tester, Duration d) async {
  final end = DateTime.now().add(d);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}
