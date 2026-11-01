import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'settings_service.dart';

/// What the app may spend. Two things decide it:
///  - whether anybody can see the app (window on screen, phone unlocked
///    with Sonda in front), and
///  - the light mode, on by itself for phones and PCs with little memory.
///
/// Decorative work (moving bars, backgrounds, the background video) only
/// runs while [visible], and lighter or not at all in [lite] mode.
class Power extends ChangeNotifier {
  Power._();
  static final instance = Power._();

  SettingsService? _settings;
  bool _visible = true;
  bool _lowEnd = false;
  String _deviceSummary = '';

  /// The app is on screen ("inactive" is a PC window without focus: it is
  /// still seen).
  bool get visible => _visible;

  /// This phone or PC has little memory or is old.
  bool get lowEnd => _lowEnd;

  /// e.g. "3 GB de RAM" (for the settings screen).
  String get deviceSummary => _deviceSummary;

  bool get lite => switch (_settings?.liteMode) {
    'on' => true,
    'off' => false,
    _ => _lowEnd,
  };

  /// Frames per second for decorative animation.
  int get fps => lite ? 15 : 30;

  static bool _isVisible(AppLifecycleState? s) =>
      s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

  Future<void> init(SettingsService settings) async {
    _settings = settings;
    // Android can start the app in the background (to offer "resume
    // music"): nothing is visible until someone opens it.
    _visible =
        !Platform.isAndroid ||
        _isVisible(WidgetsBinding.instance.lifecycleState);
    AppLifecycleListener(onStateChange: _onLifecycle);
    var wasLite = lite;
    void check() {
      if (lite == wasLite) return;
      wasLite = lite;
      notifyListeners();
    }

    settings.addListener(check);
    await _detect();
    check();
  }

  void _onLifecycle(AppLifecycleState s) {
    final v = _isVisible(s);
    if (v == _visible) return;
    _visible = v;
    notifyListeners();
  }

  Future<void> _detect() async {
    try {
      if (Platform.isAndroid) {
        final info = await const MethodChannel('sonda/device')
            .invokeMapMethod<String, dynamic>('info');
        final total = (info?['totalMem'] as num?)?.toInt() ?? 0;
        final lowRam = info?['lowRam'] == true;
        final sdk = (info?['sdk'] as num?)?.toInt() ?? 99;
        // A "4 GB" phone reports about 3.6 GB; 3 GB and less is low end.
        _lowEnd = lowRam || (total > 0 && total < 3.2e9) || sdk < 26;
        _deviceSummary = _gb(total);
      } else {
        final total = Platform.isWindows
            ? _windowsTotalMemory()
            : Platform.isMacOS || Platform.isIOS
            ? _appleTotalMemory()
            : _linuxTotalMemory();
        final cores = Platform.numberOfProcessors;
        // 4 GB of RAM or a dual-core: an old or very basic PC. An iPhone
        // with 3 GB or less (up to the 11) is the low end.
        _lowEnd = Platform.isIOS
            ? total > 0 && total < 3.5e9
            : (total > 0 && total < 6e9) || cores <= 2;
        _deviceSummary = [
          if (total > 0) _gb(total),
          '$cores núcleos',
        ].join(', ');
      }
    } catch (e) {
      debugPrint('Device check failed: $e');
    }
  }

  static String _gb(int bytes) {
    if (bytes <= 0) return '';
    final gb = bytes / (1 << 30);
    return '${gb < 10 ? gb.toStringAsFixed(1).replaceAll('.', ',') : gb.round()} GB de RAM';
  }

  /// sysctl hw.memsize (Mac and iPhone).
  static int _appleTotalMemory() {
    final sysctl = DynamicLibrary.process()
        .lookupFunction<
          Int32 Function(
            Pointer<Utf8>,
            Pointer<Int64>,
            Pointer<IntPtr>,
            Pointer<Void>,
            IntPtr,
          ),
          int Function(
            Pointer<Utf8>,
            Pointer<Int64>,
            Pointer<IntPtr>,
            Pointer<Void>,
            int,
          )
        >('sysctlbyname');
    final name = 'hw.memsize'.toNativeUtf8();
    final value = calloc<Int64>();
    final size = calloc<IntPtr>()..value = sizeOf<Int64>();
    try {
      return sysctl(name, value, size, nullptr, 0) == 0 ? value.value : 0;
    } finally {
      calloc.free(name);
      calloc.free(value);
      calloc.free(size);
    }
  }

  static int _linuxTotalMemory() {
    final line = File('/proc/meminfo')
        .readAsLinesSync()
        .firstWhere((l) => l.startsWith('MemTotal:'), orElse: () => '');
    final kb = int.tryParse(RegExp(r'\d+').stringMatch(line) ?? '') ?? 0;
    return kb * 1024;
  }

  /// GlobalMemoryStatusEx from kernel32 (MEMORYSTATUSEX is 64 bytes; the
  /// total physical memory is the 64-bit value at offset 8).
  static int _windowsTotalMemory() {
    final k32 = DynamicLibrary.open('kernel32.dll');
    final localAlloc = k32
        .lookupFunction<
          Pointer<Uint8> Function(Uint32, IntPtr),
          Pointer<Uint8> Function(int, int)
        >('LocalAlloc');
    final localFree = k32
        .lookupFunction<
          IntPtr Function(Pointer<Uint8>),
          int Function(Pointer<Uint8>)
        >('LocalFree');
    final status = k32
        .lookupFunction<
          Int32 Function(Pointer<Uint8>),
          int Function(Pointer<Uint8>)
        >('GlobalMemoryStatusEx');
    const lptr = 0x40; // zero-initialised
    final buf = localAlloc(lptr, 64);
    if (buf == nullptr) return 0;
    try {
      buf.cast<Uint32>().value = 64; // dwLength
      if (status(buf) == 0) return 0;
      return (buf + 8).cast<Uint64>().value;
    } finally {
      localFree(buf);
    }
  }
}

/// Calls [onFrame] a few times a second ([Power.fps]) with a timer, instead
/// of a vsync Ticker. A Ticker asks for a frame on every vsync (60 to 144 a
/// second) even when its callback skips most of them, and every frame makes
/// the GPU draw the whole window again. With the timer, the window is only
/// redrawn when the animation really moves.
///
/// All pacers share one timer, so several animations on screen (the bars,
/// the background lights, the logo) change in the same frame: 30 frames a
/// second in total, not 30 for each of them.
///
/// Runs while [start]ed, the app is visible and [enabled] (set it from
/// `TickerMode.valuesOf(context).enabled`, false under another page). [onFrame] gets the
/// seconds since the previous frame and returns false to stop.
class FramePacer {
  FramePacer(this.onFrame) {
    Power.instance.addListener(_sync);
  }

  final bool Function(double dt) onFrame;
  bool _wanted = false;
  bool _enabled = true;
  bool _disposed = false;
  int _lastUs = 0;

  static final _active = <FramePacer>{};
  static Timer? _timer;
  static int _timerFps = 0;
  static final _clock = Stopwatch()..start();

  bool get running => _active.contains(this);

  set enabled(bool v) {
    if (v == _enabled) return;
    _enabled = v;
    _sync();
  }

  void start() {
    _wanted = true;
    _sync();
  }

  void stop() {
    _wanted = false;
    _sync();
  }

  void _sync() {
    final power = Power.instance;
    final run = _wanted && _enabled && power.visible && !_disposed;
    if (run && !running) {
      _active.add(this);
      _lastUs = _clock.elapsedMicroseconds - 1000000 ~/ power.fps;
      _updateTimer();
      _tick(_clock.elapsedMicroseconds);
    } else if (!run && running) {
      _active.remove(this);
      _updateTimer();
    } else {
      // The frame rate may have changed (light mode).
      _updateTimer();
    }
  }

  static void _updateTimer() {
    final fps = Power.instance.fps;
    if (_active.isEmpty) {
      _timer?.cancel();
      _timer = null;
    } else if (_timer == null || _timerFps != fps) {
      _timer?.cancel();
      _timerFps = fps;
      _timer = Timer.periodic(
        Duration(microseconds: 1000000 ~/ fps),
        (_) => _tickAll(),
      );
    }
  }

  static void _tickAll() {
    final now = _clock.elapsedMicroseconds;
    for (final p in List.of(_active)) {
      if (_active.contains(p)) p._tick(now);
    }
  }

  void _tick(int now) {
    final dt = ((now - _lastUs) / 1e6).clamp(0.0, 0.25);
    _lastUs = now;
    if (!onFrame(dt)) stop();
  }

  void dispose() {
    _disposed = true;
    _active.remove(this);
    _updateTimer();
    Power.instance.removeListener(_sync);
  }
}
