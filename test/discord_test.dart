import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/models/song.dart';
import 'package:sonda/services/discord_presence.dart';

/// A pretend Discord: reads frames, answers the handshake.
class FakeDiscord {
  FakeDiscord(this.server, {this.validId = '1234567890123456789'}) {
    server.listen((s) {
      socket = s;
      var buffer = <int>[];
      s.listen((bytes) {
        buffer = [...buffer, ...bytes];
        while (buffer.length >= 8) {
          final head = ByteData.sublistView(Uint8List.fromList(buffer), 0, 8);
          final op = head.getInt32(0, Endian.little);
          final len = head.getInt32(4, Endian.little);
          if (buffer.length < 8 + len) break;
          final body = jsonDecode(
            utf8.decode(buffer.sublist(8, 8 + len)),
          ) as Map<String, dynamic>;
          buffer = buffer.sublist(8 + len);
          frames.add((op, body));
          if (op == 0) {
            if (body['client_id'] == validId) {
              send(1, {
                'cmd': 'DISPATCH',
                'evt': 'READY',
                'data': {'v': 1},
              });
            } else {
              send(2, {'code': 4000, 'message': 'Invalid Client ID'});
              s.close();
            }
          }
          if (!_got.isClosed) _got.add(null);
        }
      });
    });
  }

  final ServerSocket server;
  final String validId;
  Socket? socket;
  final frames = <(int, Map<String, dynamic>)>[];
  final _got = StreamController<void>.broadcast();

  void send(int op, Map<String, dynamic> body) {
    final json = utf8.encode(jsonEncode(body));
    final head = ByteData(8)
      ..setInt32(0, op, Endian.little)
      ..setInt32(4, json.length, Endian.little);
    socket!.add([...head.buffer.asUint8List(), ...json]);
  }

  Future<void> waitFrames(int n) async {
    while (frames.length < n) {
      await _got.stream.first.timeout(const Duration(seconds: 5));
    }
  }
}

void main() {
  late Directory dir;
  late ServerSocket server;
  late FakeDiscord discord;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('discord');
    final path = '${dir.path}/discord-ipc-0';
    server = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    discord = FakeDiscord(server);
    DiscordIpc.paths = ['${dir.path}/discord-ipc-1', path];
  });

  tearDown(() async {
    DiscordIpc.paths = null;
    await server.close();
    await dir.delete(recursive: true);
  });

  test('says hello as the app and shows the song', () async {
    final ipc = await DiscordIpc.connect('1234567890123456789');
    expect(ipc, isNotNull);
    expect(discord.frames.first.$1, 0);
    expect(discord.frames.first.$2['client_id'], '1234567890123456789');

    final song = Song(
      id: 's1',
      fileName: 'a.mp3',
      title: 'Uno',
      artist: 'B',
      album: '',
      addedAt: 0,
      durationMs: 180000,
    );
    final now = DateTime.fromMillisecondsSinceEpoch(1000000000);
    final activity = DiscordPresence.activityFor(
      song,
      position: const Duration(seconds: 30),
      duration: const Duration(minutes: 3),
      now: now,
    );
    ipc!.setActivity(activity);
    await discord.waitFrames(2);
    final (op, body) = discord.frames[1];
    expect(op, 1);
    expect(body['cmd'], 'SET_ACTIVITY');
    final args = body['args'] as Map<String, dynamic>;
    expect(args['pid'], pid);
    final a = args['activity'] as Map<String, dynamic>;
    expect(a['type'], 2);
    expect(a['details'], 'Uno');
    // Discord wants at least two characters.
    expect((a['state'] as String).length, 2);
    expect((a['assets'] as Map)['large_text'], 'Sonda');
    final t = a['timestamps'] as Map<String, dynamic>;
    expect(t['start'], 1000000000 - 30000);
    expect(t['end'], 1000000000 + 150000);

    // Nothing playing: the activity goes away.
    ipc.setActivity(null);
    await discord.waitFrames(3);
    expect((discord.frames[2].$2['args'] as Map)['activity'], isNull);

    // Ping from Discord gets its pong.
    discord.send(3, {'n': 1});
    await discord.waitFrames(4);
    expect(discord.frames[3].$1, 4);
    expect(discord.frames[3].$2['n'], 1);

    await ipc.close();
    expect(ipc.isClosed, isTrue);
  }, skip: Platform.isWindows);

  test('a wrong app id gives no connection', () async {
    final ipc = await DiscordIpc.connect('999999999999999999');
    expect(ipc, isNull);
  }, skip: Platform.isWindows);

  test('no Discord running: null, quickly', () async {
    DiscordIpc.paths = ['${dir.path}/nada'];
    final ipc = await DiscordIpc.connect('1234567890123456789');
    expect(ipc, isNull);
  }, skip: Platform.isWindows);

  test('speed changes when the song ends', () {
    final song = Song(
      id: 's1',
      fileName: 'a.mp3',
      title: 'Una canción',
      artist: 'Artista',
      album: 'Disco',
      addedAt: 0,
      durationMs: 120000,
    );
    final now = DateTime.fromMillisecondsSinceEpoch(5000000);
    final a = DiscordPresence.activityFor(
      song,
      position: const Duration(seconds: 20),
      duration: const Duration(minutes: 2),
      speed: 2,
      now: now,
    );
    final t = a['timestamps'] as Map<String, dynamic>;
    expect(t['end'], 5000000 + 50000);
    expect((a['assets'] as Map)['large_text'], 'Disco');
  });
}
