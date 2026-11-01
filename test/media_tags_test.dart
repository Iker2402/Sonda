import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/media_processing.dart';

void main() {
  late Directory covers;
  setUp(() => covers = Directory.systemTemp.createTempSync('portadas'));
  tearDown(() => covers.deleteSync(recursive: true));

  test(
    'mp3 from YouTube: clean title, artist, full date and comment',
    () async {
      final r = await processMediaFile(
        mediaPath: 'test/fixtures/tags.mp3',
        coversDir: covers.path,
        id: 'a',
        originalName: 'yt_[dQw4w9WgXcQ]',
      );
      expect(r.title, 'DESPECHÁ');
      expect(r.artist, 'Rosalía');
      // "20230728" in the tag (the general reader makes no sense of it).
      expect(r.year, 2023);
      expect(r.description, 'Escucha DESPECHÁ ya en todas las plataformas');
    },
  );

  test('m4a: description and date from its own tags', () async {
    final r = await processMediaFile(
      mediaPath: 'test/fixtures/tags.m4a',
      coversDir: covers.path,
      id: 'b',
    );
    expect(r.title, 'DtMF');
    expect(r.artist, 'Bad Bunny');
    expect(r.year, 2025);
    expect(r.description, 'Descripción del vídeo con ñ');
  });
}
