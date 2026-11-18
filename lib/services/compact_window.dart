import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:window_manager/window_manager.dart';

import 'settings_service.dart';

/// The two small windows of the PC version, always on top of the rest.
enum CompactMode {
  /// Cover, title and the buttons, in a corner.
  mini(Size(380, 150), Alignment.bottomRight),

  /// The line of the lyrics being sung, in a long strip.
  lyrics(Size(780, 124), Alignment.bottomCenter);

  const CompactMode(this.size, this.corner);
  final Size size;

  /// Where it goes the first time.
  final Alignment corner;
}

/// Turns Sonda's window into the mini player or the floating lyrics and
/// back (Windows and Linux). The big window's place is kept and put back,
/// and each small one remembers where it was dragged.
class CompactWindow extends ChangeNotifier {
  CompactWindow(this.settings);
  final SettingsService settings;

  static bool get supported => Platform.isWindows || Platform.isLinux;

  CompactMode? _mode;
  CompactMode? get mode => _mode;
  bool get active => _mode != null;

  Rect? _bigBounds;

  /// Where the big window was before it shrank.
  Rect? get bigBounds => _bigBounds;
  bool _wasMaximized = false;
  bool _busy = false;

  Future<void> enter(CompactMode m) async {
    if (!supported || _busy || _mode == m) return;
    _busy = true;
    try {
      if (_mode == null) {
        _wasMaximized = await _try(windowManager.isMaximized) ?? false;
        if (_wasMaximized) await _try(windowManager.unmaximize);
        _bigBounds = await _try(windowManager.getBounds);
        await _try(
          () => windowManager.setTitleBarStyle(
            TitleBarStyle.hidden,
            windowButtonVisibility: false,
          ),
        );
        await _try(() => windowManager.setAlwaysOnTop(true));
      } else if (Platform.isWindows) {
        await _try(() => windowManager.setResizable(true));
      }
      _mode = m;
      notifyListeners();
      await _try(() => windowManager.setMinimumSize(m.size));
      // The first time, a little away from the corner of the screen.
      final at =
          settings.compactPosition(m.name) ??
          await _try(() async {
            final p = await calcWindowPosition(m.size, m.corner);
            return p - Offset(m.corner.x * 20, m.corner.y * 20);
          });
      if (at != null) {
        await _try(() => windowManager.setBounds(at & m.size));
      } else {
        await _try(() => windowManager.setSize(m.size));
      }
      // Windows keeps a border to resize it by. GTK does not resize a window
      // marked like this at all; there the window has no border anyway.
      if (Platform.isWindows) {
        await _try(() => windowManager.setResizable(false));
        await _try(() => windowManager.setMaximizable(false));
      }
    } finally {
      _busy = false;
    }
  }

  /// Back to the big window, where it was.
  Future<void> exit() async {
    if (_mode == null || _busy) return;
    _busy = true;
    try {
      _mode = null;
      notifyListeners();
      await _try(() => windowManager.setAlwaysOnTop(false));
      await _try(() => windowManager.setTitleBarStyle(TitleBarStyle.normal));
      if (Platform.isWindows) {
        await _try(() => windowManager.setResizable(true));
        await _try(() => windowManager.setMaximizable(true));
      }
      final b = _bigBounds;
      if (b != null) await _try(() => windowManager.setBounds(b));
      await _try(() => windowManager.setMinimumSize(const Size(420, 560)));
      if (_wasMaximized) await _try(windowManager.maximize);
      await _try(windowManager.focus);
    } finally {
      _busy = false;
    }
  }

  /// Called when the small window was dragged.
  Future<void> rememberPosition() async {
    final m = _mode;
    if (m == null || _busy) return;
    final r = await _try(windowManager.getBounds);
    if (r != null && _mode == m) settings.setCompactPosition(m.name, r.topLeft);
  }

  static Future<T?> _try<T>(Future<T> Function() f) async {
    try {
      return await f();
    } catch (e) {
      debugPrint('compact window: $e');
      return null;
    }
  }
}
