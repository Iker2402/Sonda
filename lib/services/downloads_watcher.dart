import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'library_service.dart';
import 'settings_service.dart';

class DownloadEntry {
  const DownloadEntry(this.uri, this.name, this.size, this.addedAt);
  final String uri;
  final String name;
  final int size;
  final int addedAt;

  /// Same key the importer stores, so files already imported are recognised.
  String get sourceKey => '${name.toLowerCase()}|$size';
}

/// Looks for music or video files that are not in the library yet and
/// offers to import them:
///  - Android: the public Downloads folder.
///  - iPhone: Sonda's own folder in Archivos (En mi iPhone › Sonda), where
///    the user copies songs from the PC or other apps. Imported files are
///    moved into the library, so they do not take the space twice.
///
/// Scans on start and whenever the app comes back to the foreground. The
/// user can ignore files (remembered by name+size) or switch it off.
class DownloadsWatcher extends ChangeNotifier with WidgetsBindingObserver {
  DownloadsWatcher(this.library, this.settings);

  final LibraryService library;
  final SettingsService settings;

  static const _channel = MethodChannel('sonda/downloads');
  static bool get supported => Platform.isAndroid || Platform.isIOS;

  /// Where the new files are looked for, as the user sees it.
  static String get placeName =>
      Platform.isIOS ? 'tu carpeta de Sonda' : 'Descargas';

  /// New files found in Downloads, newest first.
  List<DownloadEntry> found = const [];

  /// True when we still have to ask for the media permission.
  bool needsPermission = false;

  /// True when the user refused for good: offer the system settings.
  bool permanentlyDenied = false;

  bool importing = false;
  bool _scanning = false;

  Future<void> init() async {
    if (!supported) return;
    WidgetsBinding.instance.addObserver(this);
    settings.addListener(_onSettings);
    await scan();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    settings.removeListener(_onSettings);
    super.dispose();
  }

  bool _lastEnabled = true;
  void _onSettings() {
    final enabled = settings.watchDownloads;
    if (enabled == _lastEnabled) return;
    _lastEnabled = enabled;
    if (enabled) {
      scan();
    } else {
      found = const [];
      needsPermission = false;
      notifyListeners();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) scan();
  }

  Future<bool> _granted() async =>
      Platform.isIOS ||
      (await _channel.invokeMethod<bool>('hasPermission') ?? false);

  /// iPhone: the media files in the app's Documents folder (what Archivos
  /// shows as En mi iPhone › Sonda), in the same shape the Android side
  /// gives.
  static Future<List<Map>> _scanDocuments() async {
    final docs = await getApplicationDocumentsDirectory();
    final out = <Map>[];
    await for (final e in docs.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final rel = p.relative(e.path, from: docs.path);
      if (p.split(rel).any((part) => part.startsWith('.'))) continue;
      final ext = p.extension(e.path).replaceFirst('.', '').toLowerCase();
      if (!LibraryService.importExtensions.contains(ext)) continue;
      final st = await e.stat();
      out.add({
        'uri': e.path,
        'name': p.basename(e.path),
        'size': st.size,
        'addedAt': st.modified.millisecondsSinceEpoch,
      });
    }
    return out;
  }

  /// Looks for new files. With [request] it asks for the permission first.
  Future<void> scan({bool request = false}) async {
    if (!supported || !settings.watchDownloads || _scanning) return;
    _scanning = true;
    try {
      var ok = await _granted();
      if (!ok && request) {
        final r = await _channel.invokeMapMethod<String, dynamic>(
          'requestPermission',
        );
        ok = r?['granted'] == true;
        permanentlyDenied = !ok && r?['permanent'] == true;
      }
      if (!ok) {
        needsPermission = true;
        notifyListeners();
        return;
      }
      needsPermission = false;
      permanentlyDenied = false;
      final raw = Platform.isIOS
          ? await _scanDocuments()
          : await _channel.invokeListMethod<Map>('scan') ?? const [];
      final known = library.allSongs
          .map((s) => s.sourceKey)
          .whereType<String>()
          .toSet();
      final ignored = settings.ignoredDownloads.toSet();
      final list = <DownloadEntry>[];
      for (final m in raw) {
        final e = DownloadEntry(
          m['uri'] as String,
          m['name'] as String,
          (m['size'] as num).toInt(),
          (m['addedAt'] as num?)?.toInt() ?? 0,
        );
        if (e.size <= 0) continue;
        if (known.contains(e.sourceKey) || ignored.contains(e.sourceKey)) {
          continue;
        }
        list.add(e);
      }
      list.sort((a, b) => b.addedAt.compareTo(a.addedAt));
      found = list;
      notifyListeners();
    } catch (e) {
      debugPrint('downloads scan: $e');
    } finally {
      _scanning = false;
    }
  }

  /// Copies the files into the app and imports them like any other file.
  Future<ImportResult?> importAll() async {
    if (importing || found.isEmpty) return null;
    importing = true;
    notifyListeners();
    final dir = Directory(p.join(library.tempDir.path, 'descargas'));
    try {
      await dir.create(recursive: true);
      final paths = <String>[];
      if (Platform.isIOS) {
        // Already files of the app: imported straight from where they are.
        final list = found;
        final result = await library.importPaths([for (final e in list) e.uri]);
        // Moved, not copied: each file now in the library leaves the folder.
        final known = library.allSongs
            .map((s) => s.sourceKey)
            .whereType<String>()
            .toSet();
        for (final e in list) {
          if (!known.contains(e.sourceKey)) continue;
          try {
            await File(e.uri).delete();
          } catch (_) {}
        }
        found = const [];
        return result;
      }
      for (final e in found) {
        final dest = p.join(dir.path, e.name);
        try {
          await _channel.invokeMethod('copy', {'uri': e.uri, 'dest': dest});
          paths.add(dest);
        } catch (err) {
          debugPrint('downloads copy ${e.name}: $err');
        }
      }
      final result = await library.importPaths(paths);
      found = const [];
      return result;
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
      importing = false;
      notifyListeners();
    }
  }

  /// Hides the files found now; they stay in Downloads.
  void ignoreAll() {
    settings.ignoredDownloads = [
      ...settings.ignoredDownloads,
      ...found.map((e) => e.sourceKey),
    ];
    found = const [];
    notifyListeners();
  }

  /// Stops watching altogether (Ajustes can turn it back on).
  void turnOff() {
    settings.watchDownloads = false;
  }

  Future<void> openSystemSettings() => _channel.invokeMethod('openSettings');
}
