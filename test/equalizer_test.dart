import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/models/song.dart';
import 'package:sonda/services/equalizer_service.dart';
import 'package:sonda/ui/group_screen.dart';

void main() {
  group('EqualizerService', () {
    test('flat gains produce no mpv filter', () {
      expect(EqualizerService.mpvFilter(null), '');
      expect(EqualizerService.mpvFilter([0, 0, 0, 0, 0]), '');
    });

    test('mpv filter only includes the bands that move', () {
      final f = EqualizerService.mpvFilter([6, 0, 0, 0, -3]);
      expect(f, startsWith('lavfi=['));
      expect(f, contains('equalizer=f=60:t=o:w=1.0:g=6.0'));
      expect(f, contains('equalizer=f=14000:t=o:w=1.0:g=-3.0'));
      expect(f, isNot(contains('f=910')));
    });

    test('gain is interpolated between bands in log frequency', () {
      const g = [0.0, 0.0, 6.0, 0.0, 0.0];
      expect(EqualizerService.gainAt(910, g), closeTo(6, 1e-9));
      expect(EqualizerService.gainAt(20, g), 0);
      expect(EqualizerService.gainAt(20000, g), 0);
      final mid = EqualizerService.gainAt(460, g);
      expect(mid, greaterThan(2.5));
      expect(mid, lessThan(3.5));
    });

    test('every preset has five bands within range', () {
      for (final p in EqualizerService.presets.values) {
        expect(p.length, 5);
        for (final v in p) {
          expect(
            v,
            inInclusiveRange(EqualizerService.minDb, EqualizerService.maxDb),
          );
        }
      }
    });
  });

  group('grouping', () {
    Song song(String title, String artist, String album) => Song(
      id: title,
      title: title,
      artist: artist,
      album: album,
      fileName: '$title.mp3',
      addedAt: 0,
    );

    test('artists are merged ignoring case and spacing', () {
      final groups = groupByArtist([
        song('a', 'Rosalía', 'Motomami'),
        song('b', 'rosalía ', 'El mal querer'),
        song('c', 'Bad Bunny', ''),
      ]);
      expect(groups.map((g) => g.name), ['Bad Bunny', 'Rosalía']);
      expect(groups.last.songs.length, 2);
      expect(groups.last.subtitle, '2 canciones · 2 álbumes');
    });

    test('albums without a name go last as "Sin álbum"', () {
      final groups = groupByAlbum([
        song('a', 'X', ''),
        song('b', 'Y', 'Zeta'),
        song('c', 'Y', 'Alfa'),
      ]);
      expect(groups.map((g) => g.name), ['Alfa', 'Zeta', 'Sin álbum']);
      expect(groups.first.subtitle, 'Y · 1 canción');
    });
  });
}
