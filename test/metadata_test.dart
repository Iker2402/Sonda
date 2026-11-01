import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/metadata_cleaner.dart';

void main() {
  CleanTags c({
    String? title,
    String? artist,
    String? album,
    String? date,
    int? year,
    String file = 'archivo',
  }) => cleanTags(
    title: title,
    artist: artist,
    album: album,
    date: date,
    year: year,
    fileName: file,
    maxYear: 2026,
  );

  test('YouTube title with the channel as artist', () {
    final r = c(
      title: 'Bad Bunny - DtMF (Official Video)',
      artist: 'BadBunnyVEVO',
    );
    expect(r.title, 'DtMF');
    expect(r.artist, 'Bad Bunny');
  });

  test('no tags: the file name of a converter', () {
    final r = c(file: 'y2mate.com - ROSALÍA - DESPECHÁ (Official Video)_1080p');
    expect(r.artist, 'ROSALÍA');
    expect(r.title, 'DESPECHÁ');
    final b = c(
      file: 'y2mate.com - Bad Bunny - Tití Me Preguntó (Video Oficial) | Un Verano Sin Ti_320kbps',
    );
    expect((b.artist, b.title), ('Bad Bunny', 'Tití Me Preguntó'));
  });

  test("yt-dlp's video id and a Topic channel", () {
    final r = c(file: 'Karol G - TQG [dQw4w9WgXcQ]');
    expect((r.artist, r.title), ('Karol G', 'TQG'));
    final t = c(title: 'DESPECHÁ', artist: 'Rosalía - Topic');
    expect((r.artist, t.title, t.artist), ('Karol G', 'DESPECHÁ', 'Rosalía'));
  });

  test('real parts of the title stay', () {
    expect(
      c(title: 'Quevedo || BZRP Music Sessions #52', artist: 'Bizarrap').title,
      'Quevedo || BZRP Music Sessions #52',
    );
    expect(
      c(title: 'Tusa (ft. Nicki Minaj)', artist: 'Karol G').title,
      'Tusa (feat. Nicki Minaj)',
    );
    expect(
      c(title: 'Flowers (Remix)', artist: 'Miley Cyrus').title,
      'Flowers (Remix)',
    );
    expect(
      c(
        title: 'Ella Baila Sola (Video Oficial)',
        artist: 'Eslabon Armado',
      ).title,
      'Ella Baila Sola',
    );
  });

  test('the artist name repeated in the title goes away', () {
    final r = c(
      title: 'Shakira - Waka Waka (This Time for Africa) (The Official 2010 FIFA World Cup™ Song)',
      artist: 'shakiraVEVO',
    );
    expect(r.artist, 'Shakira');
    expect(r.title, 'Waka Waka (This Time for Africa)');
    final swapped = c(title: 'Despacito - Luis Fonsi', artist: 'Luis Fonsi');
    expect(swapped.title, 'Despacito');
  });

  test('placeholder tags are ignored', () {
    final r = c(
      title: 'Track 01',
      artist: 'Unknown Artist',
      file: 'Aitana - Mon Amour',
    );
    expect((r.artist, r.title), ('Aitana', 'Mon Amour'));
  });

  test('a title tag without artist takes it from the file name', () {
    final r = c(
      title: 'Mon Amour',
      file: 'Aitana - Mon Amour (Official Video)',
    );
    expect(r.artist, 'Aitana');
  });

  test('broken accents, years and albums', () {
    expect(c(title: 'CanciÃ³n de prueba').title, 'Canción de prueba');
    expect(c(title: 'x', year: 0).year, isNull);
    expect(c(title: 'x', date: '20231015').year, 2023);
    expect(c(title: 'x', date: '2019-05-31T07:00:00Z').year, 2019);
    expect(c(title: 'x', date: '3000').year, isNull);
    expect(c(title: 'x', album: 'YouTube').album, isNull);
    expect(c(title: 'Hola', album: 'Hola').album, isNull);
    expect(c(title: 'Hola', album: 'Motomami').album, 'Motomami');
  });

  test('descriptions are trimmed and technical comments dropped', () {
    expect(cleanDescription('  Letra y música  '), 'Letra y música');
    expect(cleanDescription('iTunNORM 0000'), isNull);
    expect(cleanDescription('Lavf60.16.100'), isNull);
    expect(cleanDescription('a' * 3000)!.length, 2001);
  });
}
