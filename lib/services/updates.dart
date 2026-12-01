import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// A newer version published in GitHub, with the file for this device.
class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.notes,
    required this.assetName,
    required this.assetUrl,
    required this.size,
  });
  final String version;

  /// What is new, from the release text (without the download list).
  final String notes;
  final String assetName;

  /// GitHub's API address of the file (it needs the key to download).
  final Uri assetUrl;
  final int size;
}

class UpdateException implements Exception {
  UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Updates from Sonda's own GitHub releases. The repository is private, so
/// GitHub only answers with the owner's key: a fine-grained token that can
/// only read this repository, pasted once in Ajustes. With it Sonda sees the
/// newest version, downloads the file for this device and installs it:
/// Android shows its usual "update this app?" window, Windows runs the
/// installer by itself and reopens Sonda, the Linux AppImage replaces
/// itself. The key only ever goes to api.github.com.
class Updates {
  static const repo = 'Iker2402/Sonda';

  @visibleForTesting
  static Uri api = Uri.parse('https://api.github.com');

  static const _channel = MethodChannel('sonda/update');

  /// This copy of Sonda can replace itself here (on Linux, only the
  /// AppImage; a build run from its folder cannot).
  static bool get supported =>
      Platform.isAndroid ||
      Platform.isWindows ||
      (Platform.isLinux && Platform.environment['APPIMAGE'] != null);

  /// The release file for this device.
  static String? get assetName {
    if (Platform.isAndroid) {
      return Abi.current() == Abi.androidArm ? 'Sonda-32bits.apk' : 'Sonda.apk';
    }
    if (Platform.isWindows) return 'Sonda-Setup.exe';
    if (Platform.isLinux) return 'Sonda-Linux.AppImage';
    return null;
  }

  static HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..userAgent = 'Sonda';

  /// True when version [a] ('1.21.0') is newer than [b].
  static bool isNewer(String a, String b) {
    List<int> parts(String v) => [
      for (final x in v.replaceFirst(RegExp('^v'), '').split(RegExp(r'[.+-]')))
        int.tryParse(x) ?? 0,
    ];
    final pa = parts(a);
    final pb = parts(b);
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  /// The release text without the list of downloads.
  @visibleForTesting
  static String notesFrom(String body) {
    final cut = body.indexOf('Descargas directas');
    return (cut >= 0 ? body.substring(0, cut) : body).trim();
  }

  /// The newest published version if it is newer than [current] and has a
  /// file for this device; null when Sonda is up to date.
  static Future<UpdateInfo?> check({
    required String token,
    required String current,
    String? asset,
  }) async {
    final name = asset ?? assetName;
    final client = _client();
    try {
      final req = await client
          .getUrl(api.replace(path: '/repos/$repo/releases/latest'))
          .timeout(const Duration(seconds: 15));
      _auth(req, token);
      req.headers.set('Accept', 'application/vnd.github+json');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final text = await utf8.decoder.bind(res).join();
      switch (res.statusCode) {
        case 200:
          break;
        case 401:
          throw UpdateException(
            'GitHub no acepta la clave (¿caducada o mal copiada?)',
          );
        case 403 || 404:
          throw UpdateException(
            'La clave no puede leer el repositorio Sonda: dale permiso de '
            'lectura de «Contents» solo para Sonda',
          );
        default:
          throw UpdateException('GitHub respondió ${res.statusCode}');
      }
      final j = jsonDecode(text) as Map<String, dynamic>;
      final version = (j['tag_name'] as String? ?? '').replaceFirst('v', '');
      if (version.isEmpty || !isNewer(version, current)) return null;
      for (final a in (j['assets'] as List? ?? const [])) {
        final m = a as Map<String, dynamic>;
        if (m['name'] != name) continue;
        return UpdateInfo(
          version: version,
          notes: notesFrom(j['body'] as String? ?? ''),
          assetName: name!,
          assetUrl: Uri.parse(m['url'] as String),
          size: (m['size'] as num?)?.toInt() ?? 0,
        );
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static void _auth(HttpClientRequest req, String token) {
    req.headers
      ..set('Authorization', 'Bearer ${token.trim()}')
      ..set('X-GitHub-Api-Version', '2022-11-28');
  }

  /// Downloads [u]'s file into [dir]. GitHub answers the API address with
  /// a short-lived link to its file store, which is fetched without the key.
  static Future<File> download(
    UpdateInfo u, {
    required String token,
    required Directory dir,
    void Function(double done)? onProgress,
  }) async {
    final client = _client();
    final part = File(p.join(dir.path, '${u.assetName}.part'));
    try {
      var req = await client.getUrl(u.assetUrl);
      req.followRedirects = false;
      _auth(req, token);
      req.headers.set('Accept', 'application/octet-stream');
      var res = await req.close();
      if (res.isRedirect) {
        final location = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>();
        if (location == null) throw UpdateException('GitHub no dio el archivo');
        req = await client.getUrl(u.assetUrl.resolve(location));
        res = await req.close();
      }
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw UpdateException(
          'No se pudo descargar ${u.assetName} (${res.statusCode})',
        );
      }
      final total = u.size > 0 ? u.size : res.contentLength;
      await dir.create(recursive: true);
      final sink = part.openWrite();
      var got = 0;
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) onProgress?.call(got / total);
        }
      } finally {
        await sink.close();
      }
      if (u.size > 0 && got != u.size) {
        throw UpdateException('La descarga se cortó; prueba otra vez');
      }
      final done = File(p.join(dir.path, u.assetName));
      if (await done.exists()) await done.delete();
      return await part.rename(done.path);
    } catch (e) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      if (e is UpdateException) rethrow;
      throw UpdateException('No se pudo descargar la versión nueva: $e');
    } finally {
      client.close(force: true);
    }
  }

  /// Where the file goes: on Linux next to the AppImage (it replaces it in
  /// place), elsewhere a temporary folder.
  static Directory downloadDir(Directory temp) {
    final appImage = Platform.environment['APPIMAGE'];
    if (Platform.isLinux && appImage != null) return File(appImage).parent;
    return Directory(p.join(temp.path, 'actualizacion'));
  }

  /// Installs the downloaded [file]. Returns only on Android, where the
  /// phone asks first; on PC Sonda closes and the new one opens.
  static Future<void> install(File file) async {
    if (Platform.isAndroid) {
      final r = await _channel.invokeMethod<String>('install', {
        'path': file.path,
      });
      if (r == 'permission') {
        throw UpdateException(
          'Permite a Sonda instalar apps (se acaba de abrir el ajuste) y '
          'vuelve a tocar «Actualizar»',
        );
      }
      return;
    }
    if (Platform.isWindows) {
      // The installer closes Sonda if it is still open, installs over it
      // and opens it again (see installer/windows.iss).
      await Process.start(file.path, const [
        '/SILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/CLOSEAPPLICATIONS',
      ], mode: ProcessStartMode.detached);
      exit(0);
    }
    if (Platform.isLinux) {
      final target = Platform.environment['APPIMAGE'];
      if (target == null) {
        throw UpdateException('Solo el AppImage se actualiza');
      }
      await Process.run('chmod', ['+x', file.path]);
      // The running copy stays mounted; the new one takes its name.
      await file.rename(target);
      await Process.start(target, const [], mode: ProcessStartMode.detached);
      exit(0);
    }
    throw UpdateException('Aquí no se puede actualizar sola');
  }
}
