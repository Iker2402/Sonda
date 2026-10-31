import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/song.dart';
import 'backup_service.dart';
import 'library_service.dart';

class SyncPeer {
  SyncPeer({required this.name, required this.address, required this.port});
  final String name;
  final String address;
  final int port;
  DateTime lastSeen = DateTime.now();

  String get key => '$address:$port';
}

class SyncProgress {
  const SyncProgress(this.label, this.done, this.total);
  final String label;
  final int done;
  final int total;
}

class SyncSummary {
  int received = 0;
  int sent = 0;
  int playlists = 0;
  int failed = 0;

  String get text {
    final parts = <String>[
      if (received > 0)
        '$received ${received == 1 ? 'canción recibida' : 'canciones recibidas'}',
      if (sent > 0)
        '$sent ${sent == 1 ? 'canción enviada' : 'canciones enviadas'}',
      if (playlists > 0) '$playlists listas nuevas',
      if (failed > 0) '$failed con errores',
    ];
    return parts.isEmpty
        ? 'Ya estaba todo igual en los dos'
        : parts.join(' · ');
  }
}

class SyncException implements Exception {
  SyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Wi-Fi sync between two devices on the same network, no internet needed.
///
/// While the sync screen is open, each device runs a small HTTP server and
/// answers UDP discovery packets, so both see each other. Picking a device
/// and typing its six-digit code copies in both directions whatever the
/// other side lacks (songs with covers, lyrics and spectra, playlists,
/// favourites). Nothing is ever deleted.
class SyncService extends ChangeNotifier {
  SyncService(
    this.library,
    this.backup, {
    this.httpPort = 47800,
    this.discoveryPort = 47801,
  });

  final LibraryService library;
  final BackupService backup;

  /// HTTP port for the transfers and UDP port for discovery.
  final int httpPort;
  final int discoveryPort;
  static const _folders = {'musica', 'portadas', 'letras', 'espectros'};

  HttpServer? _server;
  RawDatagramSocket? _udp;
  Timer? _discoverTimer;
  Timer? _pruneTimer;

  String code = '';
  String? localAddress;
  final Map<String, SyncPeer> _peers = {};
  List<SyncPeer> get peers =>
      _peers.values.toList()..sort((a, b) => a.name.compareTo(b.name));

  SyncProgress? progress;
  bool get busy => progress != null;
  SyncSummary? lastSummary;
  String? lastError;
  bool get running => _server != null;

  String get deviceName {
    if (Platform.isAndroid) return 'Móvil';
    if (Platform.isIOS) return 'iPhone';
    final host = Platform.localHostname;
    return Platform.isWindows ? 'PC $host' : host;
  }

  // ------------------------------------------------------------ lifecycle

  Future<void> start() async {
    if (running) return;
    code = (100000 + Random.secure().nextInt(900000)).toString();
    lastError = null;
    try {
      _server = await HttpServer.bind(
        InternetAddress.anyIPv4,
        httpPort,
        shared: true,
      );
      _server!.listen(_handle, onError: (e) => debugPrint('sync http: $e'));
    } catch (e) {
      lastError = 'No se pudo abrir el puerto $httpPort: $e';
      notifyListeners();
      return;
    }
    try {
      _udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
        reusePort: true,
      );
      _udp!.broadcastEnabled = true;
      _udp!.listen(_onUdp);
    } catch (e) {
      debugPrint('sync udp: $e');
    }
    localAddress = await _findLocalAddress();
    _discoverTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _broadcast(),
    );
    _pruneTimer = Timer.periodic(const Duration(seconds: 5), (_) => _prune());
    _broadcast();
    notifyListeners();
  }

  Future<void> stop() async {
    _discoverTimer?.cancel();
    _pruneTimer?.cancel();
    _discoverTimer = null;
    _pruneTimer = null;
    _udp?.close();
    _udp = null;
    await _server?.close(force: true);
    _server = null;
    _peers.clear();
    notifyListeners();
  }

  Future<String?> _findLocalAddress() async {
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final i in list) {
        for (final a in i.addresses) {
          if (!a.isLoopback && !a.isLinkLocal) return a.address;
        }
      }
    } catch (_) {}
    return null;
  }

  // ------------------------------------------------------------ discovery

  void _broadcast() {
    final udp = _udp;
    if (udp == null) return;
    final msg = utf8.encode('SONDA?|$deviceName|$httpPort');
    try {
      udp.send(msg, InternetAddress('255.255.255.255'), discoveryPort);
    } catch (e) {
      debugPrint('sync broadcast: $e');
    }
  }

  void _onUdp(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final dg = _udp?.receive();
    if (dg == null) return;
    final text = utf8.decode(dg.data, allowMalformed: true);
    final parts = text.split('|');
    if (parts.length < 3) return;
    final port = int.tryParse(parts[2]) ?? httpPort;
    if (dg.address.address == localAddress) return;
    if (parts[0] == 'SONDA?') {
      _seen(parts[1], dg.address.address, port);
      // Answer directly so the other side finds us even if broadcasts are
      // filtered on its network.
      final reply = utf8.encode('SONDA!|$deviceName|$httpPort');
      _udp?.send(reply, dg.address, discoveryPort);
    } else if (parts[0] == 'SONDA!') {
      _seen(parts[1], dg.address.address, port);
    }
  }

  void _seen(String name, String address, int port) {
    final key = '$address:$port';
    final existing = _peers[key];
    if (existing != null) {
      existing.lastSeen = DateTime.now();
      return;
    }
    _peers[key] = SyncPeer(name: name, address: address, port: port);
    notifyListeners();
  }

  void _prune() {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 12));
    final before = _peers.length;
    _peers.removeWhere((_, peer) => peer.lastSeen.isBefore(cutoff));
    if (_peers.length != before) notifyListeners();
  }

  // ------------------------------------------------------------ server

  bool _authorized(HttpRequest req) {
    final given =
        req.headers.value('x-sonda-code') ?? req.uri.queryParameters['code'];
    return given != null && given == code;
  }

  static bool _safeName(String s) =>
      s.isNotEmpty &&
      !s.contains('/') &&
      !s.contains('\\') &&
      !s.contains('..');

  Directory get _inbox => Directory(p.join(library.tempDir.path, 'sync-in'));

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final seg = req.uri.pathSegments;
      if (seg.isEmpty || seg.first != 'sonda') {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      if (!_authorized(req)) {
        res.statusCode = HttpStatus.forbidden;
        res.write('Código incorrecto');
        return;
      }
      final route = seg.length > 1 ? seg[1] : '';
      if (req.method == 'GET' && route == 'info') {
        await library.saveNow();
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'name': deviceName,
            'songs': [
              for (final s in library.allSongs)
                {
                  ...s.toJson(),
                  'size': await File(library.musicPath(s)).length(),
                },
            ],
            'playlists': library.playlists.map((pl) => pl.toJson()).toList(),
          }),
        );
      } else if (req.method == 'GET' && route == 'file' && seg.length == 4) {
        final folder = seg[2];
        final name = seg[3];
        if (!_folders.contains(folder) || !_safeName(name)) {
          res.statusCode = HttpStatus.badRequest;
          return;
        }
        final f = File(p.join(library.root.path, folder, name));
        if (!await f.exists()) {
          res.statusCode = HttpStatus.notFound;
          return;
        }
        res.headers.contentType = ContentType.binary;
        res.headers.contentLength = await f.length();
        await res.addStream(f.openRead());
      } else if (req.method == 'PUT' && route == 'file' && seg.length == 4) {
        final folder = seg[2];
        final name = seg[3];
        if (!_folders.contains(folder) || !_safeName(name)) {
          res.statusCode = HttpStatus.badRequest;
          return;
        }
        final f = File(p.join(_inbox.path, folder, name));
        await f.parent.create(recursive: true);
        final sink = f.openWrite();
        try {
          await req.forEach(sink.add);
        } finally {
          await sink.close();
        }
        res.write('ok');
      } else if (req.method == 'POST' && route == 'song') {
        final body = await utf8.decoder.bind(req).join();
        final song = Song.fromJson(jsonDecode(body) as Map<String, dynamic>);
        final outcome = await backup.mergeSongFrom(song, _inbox);
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'outcome': outcome.name}));
      } else if (req.method == 'POST' && route == 'playlist') {
        final body = await utf8.decoder.bind(req).join();
        final pl = Playlist.fromJson(jsonDecode(body) as Map<String, dynamic>);
        final added = await backup.mergePlaylistFrom(pl, _inbox);
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'added': added}));
      } else if (req.method == 'POST' && route == 'done') {
        await library.saveNow();
        try {
          await _inbox.delete(recursive: true);
        } catch (_) {}
        res.write('ok');
      } else {
        res.statusCode = HttpStatus.notFound;
      }
    } catch (e) {
      debugPrint('sync request ${req.uri}: $e');
      res.statusCode = HttpStatus.internalServerError;
    } finally {
      await res.close();
    }
  }

  // ------------------------------------------------------------ client

  /// Copies in both directions with the device at [peer] whose code is
  /// [peerCode]. Throws [SyncException] with a readable message.
  Future<SyncSummary> syncWith(SyncPeer peer, String peerCode) async {
    if (busy) throw SyncException('Ya hay una sincronización en marcha');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    final summary = SyncSummary();
    lastError = null;
    lastSummary = null;
    final staging = Directory(
      p.join(
        library.tempDir.path,
        'sync-${DateTime.now().millisecondsSinceEpoch}',
      ),
    );
    Uri url(String path) => Uri(
      scheme: 'http',
      host: peer.address,
      port: peer.port,
      path: '/sonda/$path',
    );
    Future<HttpClientResponse> send(
      String method,
      String path, {
      String? body,
      File? file,
    }) async {
      final req = await client.openUrl(method, url(path));
      req.headers.set('x-sonda-code', peerCode);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(body);
      } else if (file != null) {
        req.headers.contentLength = await file.length();
        await req.addStream(file.openRead());
      }
      final resp = await req.close();
      if (resp.statusCode == HttpStatus.forbidden) {
        await resp.drain<void>();
        throw SyncException('El código no es correcto');
      }
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        throw SyncException('El otro dispositivo respondió ${resp.statusCode}');
      }
      return resp;
    }

    try {
      _setProgress('Conectando con ${peer.name}', 0, 0);
      await library.saveNow();
      final infoResp = await send('GET', 'info');
      final info = jsonDecode(
        await utf8.decoder.bind(infoResp).join(),
      ) as Map<String, dynamic>;
      final remoteSongs = [
        for (final j in (info['songs'] as List? ?? const []))
          Song.fromJson(j as Map<String, dynamic>),
      ];
      final remotePlaylists = [
        for (final j in (info['playlists'] as List? ?? const []))
          Playlist.fromJson(j as Map<String, dynamic>),
      ];
      final remoteIds = remoteSongs.map((s) => s.id).toSet();
      final remoteKeys = remoteSongs
          .map((s) => s.sourceKey)
          .whereType<String>()
          .toSet();

      Song? localMatch(Song remote) =>
          library.byId(remote.id) ??
          (remote.sourceKey == null
              ? null
              : library.allSongs
                    .where((s) => s.sourceKey == remote.sourceKey)
                    .firstOrNull);

      final toPull = remoteSongs.where((s) => localMatch(s) == null).toList();
      final toPush = library.allSongs
          .where(
            (s) =>
                !remoteIds.contains(s.id) &&
                (s.sourceKey == null || !remoteKeys.contains(s.sourceKey)),
          )
          .toList();
      final total = toPull.length + toPush.length;
      var done = 0;

      Future<void> download(String folder, String? name) async {
        if (name == null) return;
        final f = File(p.join(staging.path, folder, name));
        await f.parent.create(recursive: true);
        final resp = await send('GET', 'file/$folder/$name');
        final sink = f.openWrite();
        try {
          await resp.forEach(sink.add);
        } finally {
          await sink.close();
        }
      }

      // 1. Receive what we lack.
      for (final s in toPull) {
        _setProgress('Recibiendo: ${s.title}', done, total);
        try {
          await download('musica', s.fileName);
          try {
            await download('portadas', s.coverFile);
          } catch (_) {
            s.coverFile = null;
          }
          try {
            await download('letras', s.lyricsFile);
          } catch (_) {
            s.lyricsFile = null;
          }
          try {
            await download('espectros', s.spectrumFile);
          } catch (_) {
            s.spectrumFile = null;
          }
          final outcome = await backup.mergeSongFrom(s, staging);
          if (outcome == MergeOutcome.added) {
            summary.received++;
          } else if (outcome == MergeOutcome.failed) {
            summary.failed++;
          }
        } on SyncException {
          rethrow;
        } catch (e) {
          debugPrint('sync pull ${s.title}: $e');
          summary.failed++;
        }
        done++;
      }
      // Songs on both sides: pick up favourites and lyrics we lack.
      for (final s in remoteSongs) {
        final mine = localMatch(s);
        if (mine == null) continue;
        if (mine.lyricsFile == null && s.lyricsFile != null) {
          try {
            await download('letras', s.lyricsFile);
          } catch (_) {
            s.lyricsFile = null;
          }
        }
        await backup.mergeSongFrom(s, staging);
      }
      for (final pl in remotePlaylists) {
        if (await backup.mergePlaylistFrom(pl, staging)) summary.playlists++;
      }

      // 2. Send what the other side lacks.
      for (final s in toPush) {
        _setProgress('Enviando: ${s.title}', done, total);
        try {
          await send(
            'PUT',
            'file/musica/${s.fileName}',
            file: File(library.musicPath(s)),
          );
          for (final (folder, name) in [
            ('portadas', s.coverFile),
            ('letras', s.lyricsFile),
            ('espectros', s.spectrumFile),
          ]) {
            if (name == null) continue;
            final f = File(p.join(library.root.path, folder, name));
            if (await f.exists()) {
              await (await send(
                'PUT',
                'file/$folder/$name',
                file: f,
              )).drain<void>();
            }
          }
          final resp = await send('POST', 'song', body: jsonEncode(s.toJson()));
          final r = jsonDecode(
            await utf8.decoder.bind(resp).join(),
          ) as Map<String, dynamic>;
          if (r['outcome'] == 'added') {
            summary.sent++;
          } else if (r['outcome'] == 'failed') {
            summary.failed++;
          }
        } on SyncException {
          rethrow;
        } catch (e) {
          debugPrint('sync push ${s.title}: $e');
          summary.failed++;
        }
        done++;
      }
      // Favourites and lyrics for songs the other side already has (same
      // id, or the same original file under another id).
      for (final s in library.allSongs) {
        final remote = remoteSongs
            .where(
              (r) =>
                  r.id == s.id ||
                  (s.sourceKey != null && r.sourceKey == s.sourceKey),
            )
            .firstOrNull;
        if (remote == null) continue;
        final favouriteToShare = s.favorite && !remote.favorite;
        final lyricsToShare = s.lyricsFile != null && remote.lyricsFile == null;
        if (!favouriteToShare && !lyricsToShare) continue;
        if (lyricsToShare) {
          final f = File(library.lyricsPath(s)!);
          if (await f.exists()) {
            await (await send(
              'PUT',
              'file/letras/${s.lyricsFile}',
              file: f,
            )).drain<void>();
          }
        }
        await (await send(
          'POST',
          'song',
          body: jsonEncode(s.toJson()),
        )).drain<void>();
      }
      for (final pl in library.playlists) {
        await (await send(
          'POST',
          'playlist',
          body: jsonEncode(pl.toJson()),
        )).drain<void>();
      }
      await (await send('POST', 'done')).drain<void>();
      await library.saveNow();
      lastSummary = summary;
      return summary;
    } on SyncException catch (e) {
      lastError = e.message;
      rethrow;
    } on SocketException catch (e) {
      lastError = 'No se pudo conectar con ${peer.name} (${e.message})';
      throw SyncException(lastError!);
    } catch (e) {
      lastError = 'Error al sincronizar: $e';
      throw SyncException(lastError!);
    } finally {
      client.close(force: true);
      try {
        await staging.delete(recursive: true);
      } catch (_) {}
      progress = null;
      notifyListeners();
    }
  }

  void _setProgress(String label, int done, int total) {
    progress = SyncProgress(label, done, total);
    notifyListeners();
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
