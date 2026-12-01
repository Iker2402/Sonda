import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'audio_handler.dart';
import 'compact_window.dart';
import 'settings_service.dart';
import 'taskbar_icon.dart';

/// PC niceties: media keys, tray icon (keep playing with the window closed)
/// and remembering the window size and position.
class DesktopIntegration with TrayListener, WindowListener {
  DesktopIntegration(this.player, this.settings, {this.compact});

  final MusicHandler player;
  final SettingsService settings;

  /// The mini player and the floating lyrics (not on Mac).
  final CompactWindow? compact;

  static bool get supported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  late final TaskbarIcon taskbarIcon = TaskbarIcon(player, settings);
  Timer? _boundsTimer;
  StreamSubscription<bool>? _playingSub;
  bool _quitting = false;

  /// Call once before `runApp`.
  static Future<void> prepare() async {
    if (!supported) return;
    await windowManager.ensureInitialized();
  }

  /// Call once after `runApp`.
  Future<void> init() async {
    if (!supported) return;
    windowManager.addListener(this);
    try {
      // Below this the layout gets cramped.
      await windowManager.setMinimumSize(const Size(420, 560));
    } catch (e) {
      debugPrint('window min size: $e');
    }
    await _restoreBounds();
    try {
      await windowManager.setPreventClose(true);
    } catch (e) {
      debugPrint('window: $e');
    }
    await _initTray();
    await _initHotkeys();
    player.currentSong.addListener(_refreshTray);
    _playingSub = player.playbackState
        .map((s) => s.playing)
        .distinct()
        .listen((_) => _refreshTray());
    if (TaskbarIcon.supported) {
      try {
        await taskbarIcon.init();
      } catch (e) {
        debugPrint('taskbar icon: $e');
      }
    }
  }

  // ---- Tray -----------------------------------------------------------

  Future<void> _initTray() async {
    try {
      await trayManager.setIcon(
        Platform.isWindows ? 'assets/icon/tray.ico' : 'assets/icon/tray.png',
      );
      await _refreshTray();
      trayManager.addListener(this);
    } catch (e) {
      debugPrint('tray: $e');
    }
  }

  Future<void> _refreshTray() async {
    final song = player.currentSong.value;
    final playing = player.playing;
    try {
      // Not available on every desktop (Linux has no tooltip).
      await trayManager.setToolTip(
        song == null ? 'Sonda' : 'Sonda · ${song.title} — ${song.artist}',
      );
    } catch (_) {}
    try {
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: 'show', label: 'Abrir Sonda'),
            MenuItem.separator(),
            MenuItem(
              key: 'play',
              label: playing ? 'Pausar' : 'Reproducir',
              disabled: song == null,
            ),
            MenuItem(key: 'next', label: 'Siguiente', disabled: song == null),
            MenuItem(key: 'prev', label: 'Anterior', disabled: song == null),
            if (compact != null) ...[
              MenuItem.separator(),
              MenuItem(key: 'mini', label: 'Miniventana'),
              MenuItem(key: 'lyrics', label: 'Letra flotante'),
            ],
            MenuItem.separator(),
            MenuItem(key: 'quit', label: 'Salir'),
          ],
        ),
      );
    } catch (e) {
      debugPrint('tray menu: $e');
    }
  }

  @override
  void onTrayIconMouseDown() => showWindow();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show':
        showWindow();
      case 'play':
        player.playing ? player.pause() : player.play();
      case 'next':
        player.skipToNext();
      case 'prev':
        player.skipToPrevious();
      case 'mini':
        unawaited(_compact(CompactMode.mini));
      case 'lyrics':
        unawaited(_compact(CompactMode.lyrics));
      case 'quit':
        quit();
    }
  }

  Future<void> _compact(CompactMode mode) async {
    await showWindow();
    await compact?.enter(mode);
  }

  Future<void> showWindow() async {
    await windowManager.show();
    taskbarIcon.setVisible(true);
    await windowManager.focus();
  }

  // ---- Media keys -----------------------------------------------------

  Future<void> _initHotkeys() async {
    final keys = <KeyCode, VoidCallback>{
      KeyCode.mediaPlayPause: () =>
          player.playing ? player.pause() : player.play(),
      KeyCode.mediaPlay: () => player.play(),
      KeyCode.mediaPause: () => player.pause(),
      KeyCode.mediaStop: () => player.pause(),
      KeyCode.mediaTrackNext: () => player.skipToNext(),
      KeyCode.mediaTrackPrevious: () => player.skipToPrevious(),
    };
    for (final entry in keys.entries) {
      try {
        await hotKeyManager.register(
          HotKey(entry.key, scope: HotKeyScope.system),
          keyDownHandler: (_) => entry.value(),
        );
      } catch (e) {
        // Some keys are not available on every desktop; that is fine.
        debugPrint('hotkey ${entry.key.name}: $e');
      }
    }
  }

  // ---- Window ---------------------------------------------------------

  Future<void> _restoreBounds() async {
    final b = settings.windowBounds;
    if (b == null) return;
    final rect = Rect.fromLTWH(b[0], b[1], b[2], b[3]);
    if (rect.width < 400 || rect.height < 300) return;
    if (rect.left.abs() > 10000 || rect.top.abs() > 10000) return;
    try {
      await windowManager.setBounds(rect);
    } catch (e) {
      debugPrint('window bounds: $e');
    }
  }

  void _saveBoundsSoon() {
    _boundsTimer?.cancel();
    _boundsTimer = Timer(const Duration(milliseconds: 600), _saveBounds);
  }

  Future<void> _saveBounds() async {
    final c = compact;
    if (c != null && c.active) {
      // The small window: its own place; the big one is kept as it was.
      await c.rememberPosition();
      return;
    }
    try {
      if (await windowManager.isMinimized()) return;
      final r = await windowManager.getBounds();
      settings.windowBounds = [r.left, r.top, r.width, r.height];
    } catch (_) {}
  }

  @override
  void onWindowMoved() => _saveBoundsSoon();

  @override
  void onWindowResized() => _saveBoundsSoon();

  @override
  void onWindowClose() async {
    if (settings.closeToTray && player.playing && !_quitting) {
      await _saveBounds();
      await windowManager.hide();
      taskbarIcon.setVisible(false);
      return;
    }
    await quit();
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    final big = compact?.bigBounds;
    if (compact?.active == true && big != null) {
      settings.windowBounds = [big.left, big.top, big.width, big.height];
    } else {
      await _saveBounds();
    }
    await player.saveSessionNow();
    try {
      await trayManager.destroy();
    } catch (_) {}
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {
      exit(0);
    }
  }

  void dispose() {
    taskbarIcon.dispose();
    _playingSub?.cancel();
    _boundsTimer?.cancel();
  }
}
