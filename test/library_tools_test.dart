import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/models/song.dart';
import 'package:sonda/services/duplicates.dart';
import 'package:sonda/services/online_tags.dart';
import 'package:sonda/services/song_match.dart';

const _unknown = 'Artista desconocido';

Song _song(
  String id,
  String title,
  String artist, {
  int ms = 200000,
  String file = 'x.mp3',
  int? cutoff,
  int plays = 0,
  String album = '',
}) => Song(
  id: id,
  title: title,
  artist: artist,
  album: album,
  fileName: '$id${file.substring(file.lastIndexOf('.'))}',
  addedAt: 0,
  durationMs: ms,
  playCount: plays,
)..cutoffHz = cutoff;

void main() {
  group('titleKey / artistKey', () {
    test('remasters, videos and feats are the same song', () {
      final k = titleKey('Bohemian Rhapsody');
      expect(titleKey('Bohemian Rhapsody - Remastered 2011'), k);
      expect(titleKey('bohemian rhapsody (Official Video)'), k);
      expect(titleKey('Bohemian Rhapsody [HD]'), k);
      expect(titleKey('Despacito (feat. Daddy Yankee)'), titleKey('Despacito'));
      expect(titleKey('Despacito ft. Daddy Yankee'), titleKey('Despacito'));
      expect(titleKey('Canción Ñoña'), 'cancion nona');
    });

    test('live, remix and acoustic are another song', () {
      final k = titleKey('Yellow');
      expect(titleKey('Yellow - Live at Glastonbury'), isNot(k));
      expect(titleKey('Yellow (Live)'), titleKey('Yellow - Live in Paris'));
      expect(titleKey('Yellow (En directo)'), titleKey('Yellow (Live)'));
      expect(titleKey('Yellow (Remix)'), isNot(k));
      expect(titleKey('Yellow (Acústico)'), titleKey('Yellow - Acoustic'));
    });

    test('artists', () {
      expect(artistKey('Queen & David Bowie'), 'queen');
      expect(artistKey('The Beatles'), 'beatles');
      expect(artistKey('Rosalía'), 'rosalia');
      expect(artistKey(_unknown, unknown: _unknown), '');
      expect(artistKeys('Luis Fonsi, Daddy Yankee feat. Justin Bieber'), {
        'luis fonsi',
        'daddy yankee',
        'justin bieber',
      });
    });
  });

  group('findDuplicates', () {
    test('groups copies and puts the best first', () {
      final songs = [
        _song('a', 'Bohemian Rhapsody', 'Queen', cutoff: 16000, plays: 9),
        _song(
          'b',
          'Bohemian Rhapsody - Remastered 2011',
          'QUEEN',
          ms: 202000,
          file: 'x.flac',
          cutoff: 21000,
        ),
        _song('c', 'Bohemian Rhapsody (Live)', 'Queen'),
        _song('d', 'Bohemian Rhapsody', 'Panic! At The Disco'),
        _song('e', 'Otra', 'Queen'),
      ];
      final groups = findDuplicates(songs, unknownArtist: _unknown);
      expect(groups, hasLength(1));
      expect(groups.single.songs.map((s) => s.id), ['b', 'a']);
      expect(groups.single.best.id, 'b');
    });

    test('very different lengths are different songs', () {
      final songs = [
        _song('a', 'Intro', 'X', ms: 60000),
        _song('b', 'Intro', 'X', ms: 180000),
      ];
      expect(findDuplicates(songs, unknownArtist: _unknown), isEmpty);
    });

    test('a video may be a bit longer than the song', () {
      final songs = [
        _song('a', 'Hola', 'Y', ms: 200000),
        _song('b', 'Hola (Video Oficial)', 'Y', ms: 209000, file: 'v.mp4'),
      ];
      expect(findDuplicates(songs, unknownArtist: _unknown), hasLength(1));
    });

    test('an unknown artist joins by title and length', () {
      final songs = [
        _song('a', 'Hola', 'Y', ms: 200000),
        _song('b', 'Hola', _unknown, ms: 201000),
      ];
      expect(findDuplicates(songs, unknownArtist: _unknown), hasLength(1));
    });

    test('ignored groups stay out', () {
      final songs = [_song('a', 'Hola', 'Y'), _song('b', 'Hola', 'Y')];
      final g = findDuplicates(songs, unknownArtist: _unknown).single;
      expect(
        findDuplicates(songs, unknownArtist: _unknown, ignored: {g.key}),
        isEmpty,
      );
    });
  });

  group('MusicBrainz', () {
    Map<String, dynamic> answer() => {
      'recordings': [
        {
          'id': 'r-live',
          'score': 100,
          'title': 'Bohemian Rhapsody (live)',
          'length': 360000,
          'artist-credit': [
            {'name': 'Queen'},
          ],
          'first-release-date': '1986',
        },
        {
          'id': 'r1',
          'score': 100,
          'title': 'Bohemian Rhapsody',
          'length': 354000,
          'artist-credit': [
            {'name': 'Queen', 'joinphrase': ''},
          ],
          'first-release-date': '1975-10-31',
          'tags': [
            {'count': 3, 'name': 'rock'},
            {'count': 5, 'name': 'british'},
            {'count': 1, 'name': 'progressive rock'},
          ],
          'releases': [
            {
              'id': 'rel-comp',
              'title': 'Greatest Hits',
              'status': 'Official',
              'date': '1981-10-26',
              'release-group': {
                'id': 'rg-comp',
                'title': 'Greatest Hits',
                'primary-type': 'Album',
                'secondary-types': ['Compilation'],
              },
            },
            {
              'id': 'rel-opera',
              'title': 'A Night at the Opera',
              'status': 'Official',
              'date': '1975-11-21',
              'release-group': {
                'id': 'rg-opera',
                'title': 'A Night at the Opera',
                'primary-type': 'Album',
              },
            },
            {
              'id': 'rel-single',
              'title': 'Bohemian Rhapsody',
              'status': 'Official',
              'date': '1975-10-31',
              'release-group': {
                'id': 'rg-single',
                'title': 'Bohemian Rhapsody',
                'primary-type': 'Single',
              },
            },
          ],
        },
        {
          'id': 'r-other',
          'score': 90,
          'title': 'Bohemian Rhapsody',
          'length': 354000,
          'artist-credit': [
            {'name': 'Panic! at the Disco'},
          ],
          'first-release-date': '2004',
        },
      ],
    };

    test('picks the original album, year and genre', () {
      final s = _song('a', 'Bohemian Rhapsody', 'Queen', ms: 355000);
      final m = OnlineTags.pickMatch(s, answer())!;
      expect(m.album, 'A Night at the Opera');
      expect(m.year, 1975);
      expect(m.genre, 'Rock');
      expect(m.releaseId, 'rel-opera');
      expect(m.releaseGroupId, 'rg-opera');
    });

    test('the album the song already has wins', () {
      final s = _song(
        'a',
        'Bohemian Rhapsody',
        'Queen',
        ms: 355000,
        album: 'Greatest Hits',
      );
      expect(OnlineTags.pickMatch(s, answer())!.releaseId, 'rel-comp');
    });

    test('another length or artist is no match', () {
      expect(
        OnlineTags.pickMatch(
          _song('a', 'Bohemian Rhapsody', 'Queen', ms: 200000),
          answer(),
        ),
        isNull,
      );
      expect(
        OnlineTags.pickMatch(
          _song('a', 'Bohemian Rhapsody', 'Otro', ms: 355000),
          answer(),
        ),
        isNull,
      );
    });

    test('asks MusicBrainz and the Cover Art Archive', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final asked = <Uri>[];
      final agents = <String?>[];
      server.listen((req) async {
        asked.add(req.uri);
        agents.add(req.headers.value(HttpHeaders.userAgentHeader));
        if (req.uri.path == '/ws/2/recording') {
          req.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(answer()));
        } else if (req.uri.path == '/release/rel-opera/front-500') {
          req.response.statusCode = 404;
        } else if (req.uri.path == '/release-group/rg-opera/front-500') {
          req.response.add(List.filled(5000, 7));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      addTearDown(() => server.close(force: true));
      final base = Uri.http('127.0.0.1:${server.port}');
      OnlineTags.musicBrainz = base;
      OnlineTags.coverArt = base;

      final s = _song(
        'a',
        'Bohemian Rhapsody',
        'Queen feat. Nadie',
        ms: 355000,
      );
      final m = await OnlineTags.find(s, unknownArtist: _unknown);
      expect(m?.album, 'A Night at the Opera');
      final q = asked.first.queryParameters['query']!;
      expect(q, 'recording:"Bohemian Rhapsody" AND artist:"Queen"');
      expect(agents.first, startsWith('Sonda/'));

      final cover = await OnlineTags.cover(m!);
      expect(cover, hasLength(5000));
      expect(
        asked.map((u) => u.path),
        contains('/release/rel-opera/front-500'),
      );
    });

    test('an unknown artist is not looked up', () async {
      final s = _song('a', 'Hola', _unknown);
      expect(await OnlineTags.find(s, unknownArtist: _unknown), isNull);
      expect(OnlineTags.needs(s), isFalse);
    });
  });
}
