import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/song.dart';
import 'backup_service.dart';
import 'library_service.dart';
import 'sync_pairs.dart';

export 'sync_pairs.dart' show SyncPair, SyncStore;

class SyncPeer {
  SyncPeer({
    required this.name,
    required this.address,
    required this.port,
    this.id,
    this.stamp,
  });
  String name;
  final String address;
  final int port;

  /// Its device id (Sonda 1.21 or newer), for the automatic sync.
  String? id;

  /// A short fingerprint of what it has to sync; it changes when its songs,
  /// favourites, lyrics or lists change.
  String? stamp;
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

  /// Songs or lists came or went (worth a notice after an automatic sync).
  bool get somethingMoved => received + sent + playlists > 0;

  String get text {
    final parts = <String>[
      if (received > 0)
        '$received ${received == 1 ? 'canción recibida' : 'canciones recibidas'}',
      if (sent > 0)
        '$sent ${sent == 1 ? 'canción enviada' : 'canciones enviadas'}',
      if (playlists > 0)
        '$playlists ${playlists == 1 ? 'lista nueva' : 'listas nuevas'}',
      if (failed > 0) '$failed con errores',
    ];
    return parts.isEmpty
        ? 'Ya estaba todo igual en los dos'
        : parts.join(' · ');
  }
}

class SyncException implements Exception {
  SyncException(this.message, {this.status});
  final String message;

  /// The other device's HTTP answer, when it gave one.
  final int? status;
  @override
  String toString() => message;
}

/// Who a request comes from: the person who typed this device's code, or a
/// paired device.
typedef _Caller = ({bool byCode, SyncPair? pair});

/// Wi-Fi sync between two devices on the same network, no internet needed.
///
/// While the sync screen is open, each device runs a small HTTP server and
/// answers UDP discovery packets, so both see each other. Picking a device
/// and typing its six-digit code copies in both directions whatever the
/// other side lacks (songs with covers, lyrics and spectra, playlists,
/// favourites). That first sync also pairs the two devices: from then on
/// they find each other by themselves whenever both have Sonda open on the
/// same Wi-Fi and copy what changed, with no code. Nothing is ever deleted
/// on the other device, and what was deleted here never comes back.
class SyncService extends ChangeNotifier {
  SyncService(
    this.library,
    this.backup,
    this.store, {
    this.httpPort = 47800,
    this.discoveryPort = 47801,
  }) {
    library.addListener(_libraryChanged);
  }

  final LibraryService library;
  final BackupService backup;
  final SyncStore store;

  /// HTTP port for the transfers and UDP port for discovery.
  final int httpPort;
  final int discoveryPort;
  static const _folders = {'musica', 'portadas', 'letras', 'espectros'};

  HttpServer? _server;
  RawDatagramSocket? _udp;
  Timer? _tick;
  int _ticks = 0;
  Future<void>? _opening;
  Timer? _closeLater;
  DateTime _lastRequest = DateTime(2000);

  /// The six-digit code, only while the sync screen is open.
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

  bool _screenOpen = false;
  bool _autoWanted = false;

  /// Syncing by itself: wanted by the app (always on PC, while on screen on
  /// the phone), allowed in the settings and with somebody to sync with.
  bool get autoOn =>
      _autoWanted && store.autoSync && store.syncPairs.isNotEmpty;

  /// A short notice after an automatic sync that brought or took songs.
  void Function(String text)? onAutoNews;

  /// Per paired device: the two fingerprints after the last sync with it,
  /// so the next one only happens when one of the two changed.
  final Map<String, String> _syncedState = {};

  /// Per paired device: no automatic try before this time.
  final Map<String, DateTime> _nextTry = {};

  /// What the other device did here during its automatic sync.
  SyncSummary _inbound = SyncSummary();

  String get deviceName {
    if (Platform.isAndroid) return 'Móvil';
    if (Platform.isIOS) return 'iPhone';
    final host = Platform.localHostname;
    return Platform.isWindows ? 'PC $host' : host;
  }

  List<SyncPair> get pairs => store.syncPairs;

  SyncPair? _pairFor(String? id) =>
      id == null ? null : pairs.where((x) => x.id == id).firstOrNull;

  bool isPaired(SyncPeer peer) => _pairFor(peer.id) != null;

  /// Stops syncing with [id] (the other device then cannot come in either).
  Future<void> forget(String id) async {
    store.syncPairs = [
      for (final x in pairs)
        if (x.id != id) x,
    ];
    _syncedState.remove(id);
    await _refreshOpen();
  }

  void _remember(SyncPair pair) {
    store.syncPairs = [
      for (final x in pairs)
        if (x.id != pair.id) x,
      pair,
    ];
  }

  // ------------------------------------------------------------ lifecycle

  /// The sync screen opened: a new code, and searching fast.
  Future<void> start() async {
    _screenOpen = true;
    code = (100000 + Random.secure().nextInt(900000)).toString();
    lastError = null;
    await _open();
    _broadcast();
    notifyListeners();
  }

  /// The sync screen closed: no more code. The automatic sync goes on if
  /// it is on.
  Future<void> stop() async {
    _screenOpen = false;
    code = '';
    await _refreshOpen();
  }

  /// Whether the app wants the automatic sync now (the phone only while
  /// Sonda is on screen).
  Future<void> setAutoWanted(bool wanted) async {
    if (_autoWanted == wanted) return;
    _autoWanted = wanted;
    await _refreshOpen();
  }

  /// After the switch in the sync screen changed.
  Future<void> refreshAuto() => _refreshOpen();

  Future<void> _refreshOpen() async {
    _closeLater?.cancel();
    if (_screenOpen || autoOn) {
      await _open();
    } else if (busy ||
        DateTime.now().difference(_lastRequest) < const Duration(seconds: 15)) {
      // A sync in either direction is still going: close after it.
      _closeLater = Timer(
        const Duration(seconds: 15),
        () => unawaited(_refreshOpen()),
      );
    } else {
      await _close();
    }
    notifyListeners();
  }

  Future<void> _open() =>
      _opening ??= _doOpen().whenComplete(() => _opening = null);

  Future<void> _doOpen() async {
    if (_server != null) return;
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
        // Windows has no SO_REUSEPORT; the address reuse is enough there.
        reusePort: !Platform.isWindows,
      );
      _udp!.broadcastEnabled = true;
      _udp!.listen(_onUdp);
    } catch (e) {
      debugPrint('sync udp: $e');
    }
    localAddress = await _findLocalAddress();
    _ticks = 0;
    _tick = Timer.periodic(const Duration(seconds: 2), (_) => _onTick());
    _broadcast();
  }

  Future<void> _close() async {
    _tick?.cancel();
    _tick = null;
    _udp?.close();
    _udp = null;
    final server = _server;
    _server = null;
    await server?.close(force: true);
    _peers.clear();
  }

  void _onTick() {
    _ticks++;
    // Every 2 s while the screen is open; every 10 s for the automatic
    // sync (the other side answers each call, so both see each other).
    if (_screenOpen || _ticks % 5 == 0) _broadcast();
    if (_ticks % 3 == 0) _prune();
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

  /// 'SONDA?|name|port|id|stamp'. Versions before 1.21 send and read only
  /// the first three parts.
  String _hello(String kind) =>
      '$kind|$deviceName|$httpPort|${store.syncDeviceId}|${stamp()}';

  void _broadcast() {
    final udp = _udp;
    if (udp == null) return;
    try {
      udp.send(
        utf8.encode(_hello('SONDA?')),
        InternetAddress('255.255.255.255'),
        discoveryPort,
      );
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
    final id = parts.length > 3 && parts[3].isNotEmpty ? parts[3] : null;
    final peerStamp = parts.length > 4 ? parts[4] : null;
    if (id == store.syncDeviceId) return;
    if (id == null && dg.address.address == localAddress) return;
    if (parts[0] == 'SONDA?') {
      // Answer directly so the other side finds us even if broadcasts are
      // filtered on its network.
      try {
        _udp?.send(utf8.encode(_hello('SONDA!')), dg.address, discoveryPort);
      } catch (_) {}
    } else if (parts[0] != 'SONDA!') {
      return;
    }
    seen(
      name: parts[1],
      address: dg.address.address,
      port: port,
      id: id,
      stamp: peerStamp,
    );
  }

  /// A device answered. Public for the tests (they cannot broadcast).
  @visibleForTesting
  void seen({
    required String name,
    required String address,
    required int port,
    String? id,
    String? stamp,
  }) {
    final key = '$address:$port';
    var peer = _peers[key];
    if (peer == null) {
      peer = _peers[key] = SyncPeer(
        name: name,
        address: address,
        port: port,
        id: id,
        stamp: stamp,
      );
      notifyListeners();
    } else {
      peer
        ..lastSeen = DateTime.now()
        ..name = name
        ..id = id ?? peer.id
        ..stamp = stamp;
    }
    _maybeAuto(peer);
  }

  void _prune() {
    final cutoff = DateTime.now().subtract(
      Duration(seconds: _screenOpen ? 12 : 35),
    );
    final before = _peers.length;
    _peers.removeWhere((_, peer) => peer.lastSeen.isBefore(cutoff));
    if (_peers.length != before) notifyListeners();
  }

  // ------------------------------------------------------------ automatic

  /// The automatic sync running now, if any (for the tests).
  @visibleForTesting
  Future<void>? autoRun;

  void _maybeAuto(SyncPeer peer) {
    final pair = _pairFor(peer.id);
    if (pair == null || !autoOn || busy) return;
    // Only one of the two starts (the one with the lower id), so they
    // never sync with each other twice at once.
    if (store.syncDeviceId.compareTo(pair.id) > 0) return;
    if (_syncedState[pair.id] == '${peer.stamp}|${stamp()}') return;
    final next = _nextTry[pair.id];
    if (next != null && DateTime.now().isBefore(next)) return;
    // While songs are being imported, wait for the whole batch.
    if (library.importProgress.value != null) return;
    _nextTry[pair.id] = DateTime.now().add(const Duration(minutes: 1));
    autoRun = _autoSync(peer, pair);
  }

  Future<void> _autoSync(SyncPeer peer, SyncPair pair) async {
    try {
      final summary = await syncNow(peer);
      if (summary.somethingMoved) {
        onAutoNews?.call('Sincronizado con ${pair.name}: ${summary.text}');
      }
    } on SyncException catch (e) {
      debugPrint('sync auto ${pair.name}: ${e.message}');
      _nextTry[pair.id] = DateTime.now().add(const Duration(minutes: 5));
    }
  }

  /// Syncs now with a paired device, with no code.
  Future<SyncSummary> syncNow(SyncPeer peer) async {
    final pair = _pairFor(peer.id);
    if (pair == null) {
      throw SyncException('Este dispositivo no está emparejado');
    }
    try {
      return await _run(peer, {
        'x-sonda-pair': '${store.syncDeviceId}:${pair.key}',
      });
    } on SyncException catch (e) {
      // It forgot this device: forget it here too.
      if (e.status == HttpStatus.forbidden) await forget(pair.id);
      rethrow;
    }
  }

  // ------------------------------------------------------------ fingerprint

  String? _stampCache;
  void _libraryChanged() => _stampCache = null;

  /// Changes whenever something the sync copies changes here: the songs,
  /// their favourite and lyrics, and the lists. Sent with every hello.
  String stamp() => _stampCache ??= _computeStamp();

  String _computeStamp() {
    var h = 0;
    for (final s in library.allSongs) {
      h =
          (h + Object.hash(s.id, s.favorite, s.lyricsFile != null)) &
          0x3fffffff;
    }
    for (final pl in library.playlists) {
      h =
          (h +
              Object.hash(
                pl.id,
                pl.name,
                pl.updatedAt,
                Object.hashAll(pl.songIds),
              )) &
          0x3fffffff;
    }
    return '${library.count}.${library.playlists.length}.'
        '${h.toRadixString(36)}';
  }

  // ------------------------------------------------------------ server

  _Caller? _caller(HttpRequest req) {
    final given =
        req.headers.value('x-sonda-code') ?? req.uri.queryParameters['code'];
    if (code.isNotEmpty && given == code) return (byCode: true, pair: null);
    final header = req.headers.value('x-sonda-pair');
    final i = header?.indexOf(':') ?? -1;
    if (header == null || i <= 0) return null;
    final pair = _pairFor(header.substring(0, i));
    if (pair == null || !_sameKey(pair.key, header.substring(i + 1))) {
      return null;
    }
    return (byCode: false, pair: pair);
  }

  /// Compares without telling by its timing how much of the key matched.
  static bool _sameKey(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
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
      final caller = _caller(req);
      if (caller == null) {
        res.statusCode = HttpStatus.forbidden;
        res.write('Código incorrecto');
        return;
      }
      final pair = caller.pair;
      final route = seg.length > 1 ? seg[1] : '';
      if (pair != null) {
        if (!store.autoSync) {
          // Automatic sync switched off here: the other side tries later.
          res.statusCode = HttpStatus.serviceUnavailable;
          return;
        }
        if (route == 'info' && busy) {
          res.statusCode = HttpStatus.conflict;
          return;
        }
      }
      _lastRequest = DateTime.now();
      if (req.method == 'GET' && route == 'info') {
        _inbound = SyncSummary();
        await library.saveNow();
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'name': deviceName,
            'id': store.syncDeviceId,
            'songs': [
              for (final s in library.allSongs)
                {
                  ...s.toJson(),
                  'size': await File(library.musicPath(s)).length(),
                },
            ],
            'playlists': library.playlists.map((pl) => pl.toJson()).toList(),
            'deleted': library.deletedSongs.toList(),
            'deletedPlaylists': library.deletedPlaylists.toList(),
          }),
        );
      } else if (req.method == 'POST' && route == 'pair' && caller.byCode) {
        final body = jsonDecode(
          await utf8.decoder.bind(req).join(),
        ) as Map<String, dynamic>;
        final id = body['id'] as String? ?? '';
        final key = body['key'] as String? ?? '';
        if (id.isEmpty || id == store.syncDeviceId || key.length < 32) {
          res.statusCode = HttpStatus.badRequest;
          return;
        }
        _remember(
          SyncPair(
            id: id,
            name: body['name'] as String? ?? 'Dispositivo',
            key: key,
          ),
        );
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'id': store.syncDeviceId, 'name': deviceName}));
        unawaited(_refreshOpen());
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
        if (folder == 'musica') _inbound.sent++;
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
        // Deleted here: it does not come back.
        final outcome = library.isDeletedSong(song)
            ? MergeOutcome.alreadyThere
            : await backup.mergeSongFrom(song, _inbox);
        if (outcome == MergeOutcome.added) _inbound.received++;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'outcome': outcome.name}));
      } else if (req.method == 'POST' && route == 'playlist') {
        final j = jsonDecode(
          await utf8.decoder.bind(req).join(),
        ) as Map<String, dynamic>;
        final added = await _takePlaylist(j);
        if (added) _inbound.playlists++;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'added': added}));
      } else if (req.method == 'POST' && route == 'done') {
        await library.saveNow();
        try {
          await _inbox.delete(recursive: true);
        } catch (_) {}
        if (pair != null && _inbound.somethingMoved) {
          onAutoNews?.call('Sincronizado con ${pair.name}: ${_inbound.text}');
        }
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'stamp': stamp()}));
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

  /// A list sent by the other device. From 1.21 on it comes already merged
  /// with ours ('merged'), so it replaces ours unless ours changed later;
  /// older versions only add the songs we lack to it.
  Future<bool> _takePlaylist(Map<String, dynamic> j) async {
    final pl = Playlist.fromJson(j);
    if (library.deletedPlaylists.contains(pl.id)) return false;
    final mine = library.playlists.where((x) => x.id == pl.id).firstOrNull;
    if (mine == null || j['merged'] != true) {
      return backup.mergePlaylistFrom(pl, _inbox);
    }
    if (pl.updatedAt >= mine.updatedAt) {
      library.applyPlaylist(
        mine,
        name: pl.name,
        ids: pl.songIds,
        updatedAt: pl.updatedAt,
      );
    }
    return false;
  }

  // ------------------------------------------------------------ client

  /// Copies in both directions with the device at [peer] whose code is
  /// [peerCode], and pairs the two for the automatic sync. Throws
  /// [SyncException] with a readable message.
  Future<SyncSummary> syncWith(SyncPeer peer, String peerCode) =>
      _run(peer, {'x-sonda-code': peerCode}, pairing: true);

  Future<SyncSummary> _run(
    SyncPeer peer,
    Map<String, String> auth, {
    bool pairing = false,
  }) async {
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
      auth.forEach(req.headers.set);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(body);
      } else if (file != null) {
        req.headers.contentLength = await file.length();
        await req.addStream(file.openRead());
      }
      final resp = await req.close();
      if (resp.statusCode == HttpStatus.ok) return resp;
      await resp.drain<void>();
      throw SyncException(switch (resp.statusCode) {
        HttpStatus.forbidden =>
          pairing
              ? 'El código no es correcto'
              : '${peer.name} ya no está emparejado con este dispositivo',
        HttpStatus.conflict => '${peer.name} está sincronizando con otro',
        HttpStatus.serviceUnavailable =>
          '${peer.name} tiene apagada la sincronización automática',
        _ => 'El otro dispositivo respondió ${resp.statusCode}',
      }, status: resp.statusCode);
    }

    Future<String> text(HttpClientResponse resp) =>
        utf8.decoder.bind(resp).join();

    try {
      _setProgress('Conectando con ${peer.name}', 0, 0);
      await library.saveNow();
      final info = jsonDecode(
        await text(await send('GET', 'info')),
      ) as Map<String, dynamic>;
      final remoteId = info['id'] as String?;
      if (remoteId != null) peer.id ??= remoteId;
      if (pairing && remoteId != null) {
        try {
          final key = randomHex(24);
          final r = jsonDecode(
            await text(
              await send(
                'POST',
                'pair',
                body: jsonEncode({
                  'id': store.syncDeviceId,
                  'name': deviceName,
                  'key': key,
                }),
              ),
            ),
          ) as Map<String, dynamic>;
          _remember(
            SyncPair(
              id: remoteId,
              name: r['name'] as String? ?? peer.name,
              key: key,
            ),
          );
        } catch (e) {
          // Pairing is a bonus: the sync itself goes on.
          debugPrint('sync pair: $e');
        }
      }
      final remoteSongs = [
        for (final j in (info['songs'] as List? ?? const []))
          Song.fromJson(j as Map<String, dynamic>),
      ];
      final remotePlaylists = [
        for (final j in (info['playlists'] as List? ?? const []))
          Playlist.fromJson(j as Map<String, dynamic>),
      ];
      final remoteDeleted = {
        ...(info['deleted'] as List? ?? const []).cast<String>(),
      };
      final remoteDeletedPlaylists = {
        ...(info['deletedPlaylists'] as List? ?? const []).cast<String>(),
      };
      final remoteIds = remoteSongs.map((s) => s.id).toSet();
      final remoteKeys = remoteSongs
          .map((s) => s.sourceKey)
          .whereType<String>()
          .toSet();
      bool deletedThere(Song s) =>
          remoteDeleted.contains(s.id) ||
          (s.sourceKey != null && remoteDeleted.contains('k:${s.sourceKey}'));

      Song? localMatch(Song remote) =>
          library.byId(remote.id) ??
          (remote.sourceKey == null
              ? null
              : library.allSongs
                    .where((s) => s.sourceKey == remote.sourceKey)
                    .firstOrNull);

      final toPull = remoteSongs
          .where((s) => localMatch(s) == null && !library.isDeletedSong(s))
          .toList();
      final toPush = library.allSongs
          .where(
            (s) =>
                !remoteIds.contains(s.id) &&
                (s.sourceKey == null || !remoteKeys.contains(s.sourceKey)) &&
                !deletedThere(s),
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
      // Songs on both sides: pick up favourites and lyrics.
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

      // The same song can have another id there (imported on each side):
      // lists are merged with the ids of each side.
      final toLocal = <String, String>{};
      for (final r in remoteSongs) {
        final m = localMatch(r);
        if (m != null) toLocal[r.id] = m.id;
      }
      final toRemote = {for (final e in toLocal.entries) e.value: e.key};
      final merged = <String, Playlist>{};
      for (final rp in remotePlaylists) {
        if (library.deletedPlaylists.contains(rp.id)) continue;
        final theirs = Playlist(
          id: rp.id,
          name: rp.name,
          songIds: [for (final id in rp.songIds) toLocal[id] ?? id],
          coverFile: rp.coverFile,
          updatedAt: rp.updatedAt,
        );
        final mine = library.playlists.where((x) => x.id == rp.id).firstOrNull;
        if (mine == null) {
          try {
            await download('portadas', rp.coverFile);
          } catch (_) {}
          if (await backup.mergePlaylistFrom(theirs, staging)) {
            summary.playlists++;
          }
          continue;
        }
        final m = mergePlaylists(
          mine,
          theirs,
          iHave: (id) => library.byId(id) != null,
          theyHave: (id) => toRemote.containsKey(id) || remoteIds.contains(id),
        );
        merged[rp.id] = m;
        library.applyPlaylist(
          mine,
          name: m.name,
          ids: m.songIds,
          updatedAt: m.updatedAt,
        );
      }

      // 2. Send what the other side lacks.
      for (final s in toPush) {
        _setProgress('Enviando: ${s.title}', done, total);
        try {
          await (await send(
            'PUT',
            'file/musica/${s.fileName}',
            file: File(library.musicPath(s)),
          )).drain<void>();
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
          final r = jsonDecode(
            await text(
              await send('POST', 'song', body: jsonEncode(s.toJson())),
            ),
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
        final favouriteToShare = Song.favoriteWins(s, remote);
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
      final remoteLists = {for (final rp in remotePlaylists) rp.id: rp};
      for (final pl in library.playlists) {
        if (remoteDeletedPlaylists.contains(pl.id)) continue;
        final m = merged[pl.id] ?? pl;
        final ids = [for (final id in m.songIds) toRemote[id] ?? id];
        final there = remoteLists[pl.id];
        if (there != null &&
            there.updatedAt == m.updatedAt &&
            there.name == m.name &&
            listEquals(there.songIds, ids)) {
          continue;
        }
        await (await send(
          'POST',
          'playlist',
          body: jsonEncode({
            ...pl.toJson(),
            'name': m.name,
            'songIds': ids,
            'updatedAt': m.updatedAt,
            'merged': true,
          }),
        )).drain<void>();
      }
      final doneBody = await text(await send('POST', 'done'));
      await library.saveNow();
      String? remoteStamp;
      try {
        remoteStamp =
            (jsonDecode(doneBody) as Map<String, dynamic>)['stamp'] as String?;
      } catch (_) {}
      if (remoteId != null && remoteStamp != null) {
        _syncedState[remoteId] = '$remoteStamp|${stamp()}';
      }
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
      if (!_screenOpen && !autoOn) unawaited(_refreshOpen());
    }
  }

  /// The version of a list both devices keep after a sync, with the ids of
  /// this device. The one changed last wins whole (its order, its name, the
  /// songs taken out of it), plus the songs of the other one that the
  /// winner does not have at all (it could not have put them). Lists with
  /// no date (before 1.21) or changed at the same moment are joined.
  @visibleForTesting
  static Playlist mergePlaylists(
    Playlist mine,
    Playlist theirs, {
    required bool Function(String id) iHave,
    required bool Function(String id) theyHave,
  }) {
    if (mine.updatedAt == theirs.updatedAt ||
        mine.updatedAt == 0 ||
        theirs.updatedAt == 0) {
      return Playlist(
        id: mine.id,
        name: mine.name,
        songIds: {...mine.songIds, ...theirs.songIds}.toList(),
        updatedAt: max(mine.updatedAt, theirs.updatedAt),
      );
    }
    final mineWins = mine.updatedAt > theirs.updatedAt;
    final winner = mineWins ? mine : theirs;
    final loser = mineWins ? theirs : mine;
    final winnerHas = mineWins ? iHave : theyHave;
    return Playlist(
      id: mine.id,
      name: winner.name,
      songIds: {
        ...winner.songIds,
        ...loser.songIds.where((id) => !winnerHas(id)),
      }.toList(),
      updatedAt: winner.updatedAt,
    );
  }

  void _setProgress(String label, int done, int total) {
    progress = SyncProgress(label, done, total);
    notifyListeners();
  }

  @override
  void dispose() {
    library.removeListener(_libraryChanged);
    _closeLater?.cancel();
    unawaited(_close());
    super.dispose();
  }
}
