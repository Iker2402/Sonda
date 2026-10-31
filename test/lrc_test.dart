import 'package:app_musica/models/song.dart';
import 'package:app_musica/utils/lrc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Lyrics.parse', () {
    test('parses synced LRC with metadata, multi-stamps and offset', () {
      final l = Lyrics.parse('''[ti:Prueba]
[ar:Alguien]
[offset:+500]
[00:12.50]Primera línea
[00:05.00][00:20.1]Repetida
[01:02.345]Última''');
      expect(l.synced, isTrue);
      expect(l.lines.map((e) => e.text).toList(), [
        'Repetida',
        'Primera línea',
        'Repetida',
        'Última',
      ]);
      expect(l.lines.first.time, const Duration(milliseconds: 4500));
      expect(l.lines[2].time, const Duration(milliseconds: 19600));
      expect(l.lines.last.time, const Duration(milliseconds: 61845));
    });

    test('indexAt finds the current line', () {
      final l = Lyrics.parse('[00:01.00]a\n[00:03.00]b\n[00:05.00]c');
      expect(l.indexAt(Duration.zero), -1);
      expect(l.indexAt(const Duration(seconds: 1)), 0);
      expect(l.indexAt(const Duration(milliseconds: 4999)), 1);
      expect(l.indexAt(const Duration(minutes: 3)), 2);
    });

    test('plain text keeps lines and trims blank edges', () {
      final l = Lyrics.parse('\n\nHola\n\nmundo\n\n');
      expect(l.synced, isFalse);
      expect(l.lines.map((e) => e.text).toList(), ['Hola', '', 'mundo']);
    });
  });

  group('Song', () {
    test('json round trip', () {
      final s = Song(
        id: 'x1',
        title: 'Canción',
        artist: 'Yo',
        album: 'A',
        fileName: 'x1.mp4',
        addedAt: 1,
        durationMs: 1000,
        style: SongStyle.neon,
        favorite: true,
        customColor: 0xFF112233,
      );
      final r = Song.fromJson(s.toJson());
      expect(r.title, 'Canción');
      expect(r.style, SongStyle.neon);
      expect(r.favorite, isTrue);
      expect(r.isVideo, isTrue);
      expect(r.themeColor, 0xFF112233);
    });

    test('songs without cover still get a stable color', () {
      Song mk() => Song(
        id: 'a',
        title: 'Hola',
        artist: 'B',
        album: '',
        fileName: 'a.mp3',
        addedAt: 0,
      );
      expect(mk().themeColor, mk().themeColor);
      expect(mk().themeColor >> 24, 0xFF);
    });
  });
}
