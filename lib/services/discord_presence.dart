import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../models/song.dart';
import 'audio_handler.dart';
import 'settings_service.dart';
import 'sync_pairs.dart' show randomHex;

class DiscordDefaults {
  /// The "Sonda" app in Discord's developer portal used when none is set
  /// in Ajustes (empty: each user puts theirs).
  static const appId = '';
}

/// Talks to the Discord app running on this PC, the way games do ("Rich
/// Presence"): a local pipe on Windows, a local socket on Linux. Nothing
/// leaves the PC from Sonda; Discord shows it to the user's friends.
class DiscordIpc {
  DiscordIpc._(this._pipe) {
    _sub = _pipe.input.listen(
      _onBytes,
      onDone: _onClosed,
      onError: (_) => _onClosed(),
      cancelOnError: true,
    );
  }

  final _Pipe _pipe;
  StreamSubscription<List<int>>? _sub;
  final _buffer = BytesBuilder();
  final _ready = Completer<String?>();
  final _closed = Completer<void>();

  /// Completes when Discord closes (or is closed).
  Future<void> get done => _closed.future;
  bool get isClosed => _closed.isCompleted;

  /// Where Discord listens; only for the tests.
  @visibleForTesting
  static List<String>? paths;

  static List<String> _candidates() {
    final fixed = paths;
    if (fixed != null) return fixed;
    if (Platform.isWindows) {
      return [
        for (var i = 0; i < 10; i++)
          r'\\.\pipe\discord-ipc-'
              '$i',
      ];
    }
    final env = Platform.environment;
    final bases = {
      env['XDG_RUNTIME_DIR'],
      env['TMPDIR'],
      env['TMP'],
      env['TEMP'],
      '/tmp',
    }.whereType<String>();
    const subs = [
      '',
      'app/com.discordapp.Discord/',
      'app/com.discordapp.DiscordCanary/',
      'snap.discord/',
      '.flatpak/dev.vencord.Vesktop/xdg-run/',
    ];
    return [
      for (final b in bases)
        for (final s in subs)
          for (var i = 0; i < 10; i++)
            '${b.endsWith('/') ? b : '$b/'}${s}discord-ipc-$i',
    ];
  }

  /// Connects as the Discord app [clientId]. Null when Discord is not open
  /// (or does not know that app).
  static Future<DiscordIpc?> connect(String clientId) async {
    for (final path in _candidates()) {
      final pipe = await _Pipe.open(path);
      if (pipe == null) continue;
      final ipc = DiscordIpc._(pipe);
      ipc._send(0, {'v': 1, 'client_id': clientId});
      final error = await ipc._ready.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => 'Discord no respondió',
      );
      if (error == null) return ipc;
      debugPrint('discord: $error');
      await ipc.close();
      // Another Discord (Canary, PTB) may be listening on the next one.
    }
    return null;
  }

  /// Shows [activity] on the user's profile; null takes it away.
  void setActivity(Map<String, dynamic>? activity) {
    _send(1, {
      'cmd': 'SET_ACTIVITY',
      'args': {'pid': pid, 'activity': activity},
      'nonce': randomHex(8),
    });
  }

  Future<void> close() async {
    if (!_closed.isCompleted) _closed.complete();
    await _sub?.cancel();
    _sub = null;
    await _pipe.close();
    if (!_ready.isCompleted) _ready.complete('cerrado');
  }

  void _send(int op, Map<String, dynamic> body) {
    if (isClosed) return;
    final json = utf8.encode(jsonEncode(body));
    final head = ByteData(8)
      ..setInt32(0, op, Endian.little)
      ..setInt32(4, json.length, Endian.little);
    try {
      _pipe.add([...head.buffer.asUint8List(), ...json]);
    } catch (e) {
      debugPrint('discord: $e');
      unawaited(close());
    }
  }

  void _onBytes(List<int> bytes) {
    _buffer.add(bytes);
    while (true) {
      final all = _buffer.toBytes();
      if (all.length < 8) return;
      final head = ByteData.sublistView(all, 0, 8);
      final op = head.getInt32(0, Endian.little);
      final length = head.getInt32(4, Endian.little);
      if (length < 0 || length > 1 << 20) {
        unawaited(close());
        return;
      }
      if (all.length < 8 + length) return;
      _buffer.clear();
      _buffer.add(all.sublist(8 + length));
      Map<String, dynamic>? body;
      try {
        body = jsonDecode(
          utf8.decode(all.sublist(8, 8 + length)),
        ) as Map<String, dynamic>;
      } catch (_) {}
      _onFrame(op, body ?? const {});
    }
  }

  void _onFrame(int op, Map<String, dynamic> body) {
    switch (op) {
      case 1: // A message.
        if (_ready.isCompleted) {
          if (body['evt'] == 'ERROR') debugPrint('discord: ${body['data']}');
          return;
        }
        if (body['evt'] == 'READY') {
          _ready.complete(null);
        } else if (body['evt'] == 'ERROR') {
          _ready.complete('${(body['data'] as Map?)?['message']}');
        }
      case 2: // Discord closes: wrong app id, or it is quitting.
        if (!_ready.isCompleted) _ready.complete('${body['message']}');
        unawaited(close());
      case 3: // Ping.
        _send(4, body);
    }
  }

  void _onClosed() {
    if (!_ready.isCompleted) _ready.complete('Discord cerró la conexión');
    unawaited(close());
  }
}

/// Shows in Discord the song playing in Sonda ("Escuchando …", with the
/// time bar), only on PC and only with the switch in Ajustes on.
class DiscordPresence {
  DiscordPresence(this.player, this.settings);

  final MusicHandler player;
  final SettingsService settings;

  static bool get supported => Platform.isWindows || Platform.isLinux;

  DiscordIpc? _ipc;
  bool _connecting = false;
  DateTime _retryAt = DateTime(0);
  DateTime _lastSent = DateTime(0);
  String? _sentKey;
  Timer? _timer;
  StreamSubscription<PlaybackState>? _stateSub;

  void start() {
    if (!supported) return;
    settings.addListener(_soon);
    player.currentSong.addListener(_soon);
    _stateSub = player.playbackState.listen((_) => _soon());
    _soon();
  }

  void dispose() {
    settings.removeListener(_soon);
    player.currentSong.removeListener(_soon);
    _stateSub?.cancel();
    _timer?.cancel();
    unawaited(_ipc?.close());
  }

  /// Gathers several changes (a skip is a pause, a new song and a play).
  void _soon([Duration wait = const Duration(milliseconds: 800)]) {
    _timer?.cancel();
    _timer = Timer(wait, () => unawaited(_push()));
  }

  Future<void> _push() async {
    final appId = settings.discordAppId;
    if (!settings.discordPresence || appId.isEmpty) {
      _sentKey = null;
      final ipc = _ipc;
      _ipc = null;
      await ipc?.close();
      return;
    }
    final song = player.currentSong.value;
    final playing = player.playing && song != null;
    final activity = playing
        ? activityFor(
            song,
            position: player.position,
            duration: player.duration ?? song.duration,
            speed: player.playbackState.value.speed,
          )
        : null;
    // The same song, started at the same second: nothing to say.
    final key = activity == null
        ? ''
        : '${song!.id}|${(activity['timestamps'] as Map)['start'] ~/ 2000}';
    final ipc = _ipc;
    if (ipc == null || ipc.isClosed) {
      _ipc = null;
      if (activity == null || _connecting) return;
      if (DateTime.now().isBefore(_retryAt)) {
        _soon(_retryAt.difference(DateTime.now()));
        return;
      }
      _connecting = true;
      final opened = await DiscordIpc.connect(appId);
      _connecting = false;
      if (opened == null) {
        // Discord closed: try again in a while, only while music plays.
        _retryAt = DateTime.now().add(const Duration(seconds: 45));
        _soon(const Duration(seconds: 46));
        return;
      }
      _ipc = opened;
      _sentKey = null;
      unawaited(
        opened.done.then((_) {
          if (_ipc == opened) _ipc = null;
        }),
      );
      _soon(Duration.zero);
      return;
    }
    if (key == _sentKey) return;
    // Discord takes at most 5 changes every 20 seconds.
    final wait = _lastSent
        .add(const Duration(seconds: 4))
        .difference(DateTime.now());
    if (wait > Duration.zero) {
      _soon(wait);
      return;
    }
    ipc.setActivity(activity);
    _sentKey = key;
    _lastSent = DateTime.now();
  }

  /// What Discord shows for [song], [position] into it.
  @visibleForTesting
  static Map<String, dynamic> activityFor(
    Song song, {
    required Duration position,
    required Duration duration,
    double speed = 1,
    DateTime? now,
  }) {
    final t = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final s = speed <= 0 ? 1.0 : speed;
    final start = t - position.inMilliseconds ~/ s;
    final left = (duration - position).inMilliseconds ~/ s;
    return {
      'type': 2, // "Escuchando"
      'status_display_type': 2, // "Escuchando <canción>" in the members list
      'details': _text(song.title, 'Sin título'),
      'state': _text(song.artist, 'Artista desconocido'),
      'timestamps': {'start': start, if (left > 0) 'end': t + left},
      'assets': {
        'large_image': 'sonda',
        'large_text': _text(song.album, 'Sonda'),
      },
    };
  }

  /// Discord wants between 2 and 128 characters.
  static String _text(String s, String empty) {
    var v = s.trim();
    if (v.isEmpty) v = empty;
    if (v.length < 2) v = '$v\u2800';
    if (v.length > 128) v = '${v.substring(0, 127)}…';
    return v;
  }
}

/// The local connection to Discord.
abstract class _Pipe {
  Stream<List<int>> get input;
  void add(List<int> bytes);
  Future<void> close();

  static Future<_Pipe?> open(String path) async {
    if (Platform.isWindows && path.startsWith(r'\\.\pipe\')) {
      return _WinPipe.open(path);
    }
    if (FileSystemEntity.typeSync(path) !=
        FileSystemEntityType.unixDomainSock) {
      return null;
    }
    try {
      final socket = await Socket.connect(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
        timeout: const Duration(seconds: 2),
      );
      return _SocketPipe(socket);
    } catch (_) {
      return null;
    }
  }
}

class _SocketPipe implements _Pipe {
  _SocketPipe(this.socket);
  final Socket socket;

  @override
  Stream<List<int>> get input => socket;

  @override
  void add(List<int> bytes) => socket.add(bytes);

  @override
  Future<void> close() async {
    try {
      await socket.close();
    } catch (_) {}
    socket.destroy();
  }
}

/// Discord's named pipe on Windows, through kernel32 (Dart has no named
/// pipes). Reads only what is waiting, so it never blocks Sonda.
class _WinPipe implements _Pipe {
  _WinPipe._(this._handle) {
    _poll = Timer.periodic(const Duration(milliseconds: 250), (_) => _read());
  }

  final int _handle;
  final _input = StreamController<List<int>>();
  Timer? _poll;
  bool _closed = false;

  static _WinPipe? open(String path) {
    final k = _Kernel32.instance;
    final name = path.toNativeUtf16();
    try {
      const genericReadWrite = 0x80000000 | 0x40000000;
      const openExisting = 3;
      final h = k.createFile(
        name,
        genericReadWrite,
        0,
        nullptr,
        openExisting,
        0,
        0,
      );
      if (h == -1 || h == 0) return null;
      return _WinPipe._(h);
    } finally {
      calloc.free(name);
    }
  }

  @override
  Stream<List<int>> get input => _input.stream;

  @override
  void add(List<int> bytes) {
    if (_closed) return;
    final k = _Kernel32.instance;
    final buf = calloc<Uint8>(bytes.length);
    final written = calloc<Uint32>();
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      if (k.writeFile(_handle, buf, bytes.length, written, nullptr) == 0) {
        throw const FileSystemException('Discord cerró la conexión');
      }
    } finally {
      calloc.free(buf);
      calloc.free(written);
    }
  }

  void _read() {
    if (_closed) return;
    final k = _Kernel32.instance;
    final avail = calloc<Uint32>();
    final got = calloc<Uint32>();
    try {
      if (k.peekNamedPipe(_handle, nullptr, 0, nullptr, avail, nullptr) == 0) {
        // Discord quit.
        unawaited(close());
        return;
      }
      final n = avail.value;
      if (n == 0) return;
      final buf = calloc<Uint8>(n);
      try {
        if (k.readFile(_handle, buf, n, got, nullptr) != 0 && got.value > 0) {
          _input.add(Uint8List.fromList(buf.asTypedList(got.value)));
        }
      } finally {
        calloc.free(buf);
      }
    } finally {
      calloc.free(avail);
      calloc.free(got);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _poll?.cancel();
    _Kernel32.instance.closeHandle(_handle);
    if (!_input.isClosed) await _input.close();
  }
}

class _Kernel32 {
  _Kernel32._(DynamicLibrary k)
    : createFile = k
          .lookupFunction<
            IntPtr Function(
              Pointer<Utf16>,
              Uint32,
              Uint32,
              Pointer<Void>,
              Uint32,
              Uint32,
              IntPtr,
            ),
            int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
          >('CreateFileW'),
      writeFile = k
          .lookupFunction<
            Int32 Function(
              IntPtr,
              Pointer<Uint8>,
              Uint32,
              Pointer<Uint32>,
              Pointer<Void>,
            ),
            int Function(
              int,
              Pointer<Uint8>,
              int,
              Pointer<Uint32>,
              Pointer<Void>,
            )
          >('WriteFile'),
      readFile = k
          .lookupFunction<
            Int32 Function(
              IntPtr,
              Pointer<Uint8>,
              Uint32,
              Pointer<Uint32>,
              Pointer<Void>,
            ),
            int Function(
              int,
              Pointer<Uint8>,
              int,
              Pointer<Uint32>,
              Pointer<Void>,
            )
          >('ReadFile'),
      peekNamedPipe = k
          .lookupFunction<
            Int32 Function(
              IntPtr,
              Pointer<Void>,
              Uint32,
              Pointer<Uint32>,
              Pointer<Uint32>,
              Pointer<Uint32>,
            ),
            int Function(
              int,
              Pointer<Void>,
              int,
              Pointer<Uint32>,
              Pointer<Uint32>,
              Pointer<Uint32>,
            )
          >('PeekNamedPipe'),
      closeHandle = k.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'CloseHandle',
      );

  static final instance = _Kernel32._(DynamicLibrary.open('kernel32.dll'));

  final int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
  createFile;
  final int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)
  writeFile;
  final int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)
  readFile;
  final int Function(
    int,
    Pointer<Void>,
    int,
    Pointer<Uint32>,
    Pointer<Uint32>,
    Pointer<Uint32>,
  )
  peekNamedPipe;
  final int Function(int) closeHandle;
}
