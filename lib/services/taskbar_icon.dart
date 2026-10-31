import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import '../ui/widgets/sonda_logo.dart';
import 'audio_handler.dart';
import 'power.dart';
import 'settings_service.dart';

/// Windows: the window and taskbar icon is drawn here so it can live: the
/// bars inside the S follow the music and it flashes purple when the song
/// changes. The timer only runs while something plays or the flash is on,
/// and not while the window is hidden in the tray.
class TaskbarIcon {
  TaskbarIcon(this.player, this.settings);

  final MusicHandler player;
  final SettingsService settings;

  static const _channel = MethodChannel('sonda/taskbar');
  static const _frame = Duration(milliseconds: 125);

  static bool get supported => Platform.isWindows;

  Timer? _timer;
  StreamSubscription<bool>? _playingSub;
  final _clock = Stopwatch()..start();
  double _lastT = 0;
  bool _busy = false;
  bool _visible = true;
  bool _enabled = false;
  bool _broken = false;
  bool _custom = false;
  int _bigSize = 32;
  int _smallSize = 16;
  LogoMeter _big = LogoMeter(sondaBarsFor(32));
  LogoMeter _small = LogoMeter(sondaBarsFor(16));
  double _sentFill = -1;

  Future<void> init() async {
    if (!supported) return;
    await SondaGlyph.ensure();
    _enabled = _wanted;
    settings.addListener(_onSettings);
    Power.instance.addListener(_onSettings);
    _playingSub = player.playbackState
        .map((s) => s.playing)
        .distinct()
        .listen((_) => _wake());
    SongPulse.instance.changes.addListener(_wake);
    _wake();
  }

  /// Off in light mode: drawing the icon 8 times a second costs a little.
  bool get _wanted => settings.animatedTaskbarIcon && !Power.instance.lite;

  void _onSettings() {
    final on = _wanted;
    if (on == _enabled) return;
    _enabled = on;
    if (on) {
      _wake();
    } else {
      _stop();
      _reset();
    }
  }

  /// The window was hidden to the tray (no taskbar button) or shown again.
  void setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    visible ? _wake() : _stop();
  }

  Future<void> _wake() async {
    if (!_enabled || !_visible || _broken || _timer != null) return;
    // Only when there is something to show: music or a flash.
    if (!player.playing && SongPulse.instance.fill == 0 && _custom) return;
    await _querySizes();
    _lastT = _clock.elapsedMicroseconds / 1e6;
    _sentFill = -1;
    _timer ??= Timer.periodic(_frame, (_) => _tickFrame());
    _tickFrame();
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _querySizes() async {
    try {
      final r = await _channel.invokeMapMethod<String, dynamic>('iconSizes');
      final big = (r?['big'] as num?)?.toInt() ?? 32;
      final small = (r?['small'] as num?)?.toInt() ?? 16;
      // The monitor DPI changed: new sizes, new bar counts.
      if (big != _bigSize) {
        _bigSize = big.clamp(16, 256);
        _big = LogoMeter(sondaBarsFor(_bigSize.toDouble()));
      }
      if (small != _smallSize) {
        _smallSize = small.clamp(16, 256);
        _small = LogoMeter(sondaBarsFor(_smallSize.toDouble()));
      }
    } on MissingPluginException {
      _broken = true;
    } catch (_) {}
  }

  Future<void> _tickFrame() async {
    if (_busy || _broken) return;
    _busy = true;
    try {
      final t = _clock.elapsedMicroseconds / 1e6;
      final dt = (t - _lastT).clamp(0.0, 0.5);
      _lastT = t;
      final moving = _big.step(dt, t) | _small.step(dt, t);
      final fill = SongPulse.instance.fill;
      // Nothing changed since the last icon: do not bother Windows.
      if (moving || fill != _sentFill || !_custom) {
        final big = await _render(_bigSize, _big.shown, fill);
        final small = await _render(_smallSize, _small.shown, fill);
        if (big != null && small != null && _enabled && _visible) {
          await _channel.invokeMethod('setIcon', {
            'bigSize': _bigSize,
            'big': big,
            'smallSize': _smallSize,
            'small': small,
          });
          _custom = true;
          _sentFill = fill;
        }
      }
      if (!moving && fill == 0 && !player.playing) _stop();
    } on MissingPluginException {
      _broken = true;
      _stop();
    } catch (_) {
      _stop();
    } finally {
      _busy = false;
    }
  }

  static Future<Uint8List?> _render(
    int size,
    Float32List levels,
    double fill,
  ) async {
    final rec = ui.PictureRecorder();
    paintSondaMark(ui.Canvas(rec), size.toDouble(), levels, fill: fill);
    final img = await rec.endRecording().toImage(size, size);
    try {
      final data = await img.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      return data?.buffer.asUint8List();
    } finally {
      img.dispose();
    }
  }

  /// Back to the icon inside the .exe.
  Future<void> _reset() async {
    if (!_custom) return;
    _custom = false;
    try {
      await _channel.invokeMethod('reset');
    } catch (_) {}
  }

  void dispose() {
    _stop();
    _playingSub?.cancel();
    settings.removeListener(_onSettings);
    Power.instance.removeListener(_onSettings);
    SongPulse.instance.changes.removeListener(_wake);
  }
}
