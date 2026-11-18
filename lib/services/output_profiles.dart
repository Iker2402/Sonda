import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'settings_service.dart';
import 'sound_service.dart';

/// Where the sound comes out.
class AudioOutput {
  const AudioOutput(this.key, this.name, this.kind);

  /// Stable for the same device ("bluetooth:Sony WH-1000XM4", "cable").
  final String key;
  final String name;

  /// altavoz, cable, bluetooth, usb, hdmi or pc.
  final String kind;

  static AudioOutput? fromMap(Map<dynamic, dynamic>? m) {
    final key = m?['key'] as String?;
    if (key == null || key.isEmpty) return null;
    return AudioOutput(
      key,
      m!['name'] as String? ?? key,
      m['kind'] as String? ?? '',
    );
  }
}

/// Tells which output is in use and when it changes.
abstract class OutputSource {
  Future<AudioOutput?> current();

  /// Fires when the output may have changed (then [current] is asked).
  Stream<void> get changes;

  void dispose() {}

  /// The one for this system, if it can tell (not on Windows yet).
  static OutputSource? forPlatform() {
    if (Platform.isAndroid) return _AndroidOutputs();
    if (Platform.isLinux) return _PulseOutputs();
    return null;
  }
}

class _AndroidOutputs extends OutputSource {
  _AndroidOutputs() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _changes.add(null);
    });
  }

  static const _channel = MethodChannel('sonda/output');
  final _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<AudioOutput?> current() async {
    try {
      return AudioOutput.fromMap(await _channel.invokeMapMethod('current'));
    } catch (e) {
      debugPrint('output: $e');
      return null;
    }
  }
}

/// Linux: the default output of PulseAudio / PipeWire.
class _PulseOutputs extends OutputSource {
  Process? _watch;
  final _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes {
    _startWatch();
    return _changes.stream;
  }

  Future<void> _startWatch() async {
    if (_watch != null) return;
    try {
      final p = await Process.start('pactl', ['subscribe']);
      _watch = p;
      p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .where((l) => l.contains('on server') || l.contains('on sink #'))
          .listen((_) => _changes.add(null));
      p.stderr.drain<void>();
    } catch (_) {
      // No pactl: one profile for everything.
    }
  }

  @override
  Future<AudioOutput?> current() async {
    try {
      final def = await Process.run('pactl', ['get-default-sink']);
      final sink = (def.stdout as String).trim();
      if (def.exitCode != 0 || sink.isEmpty) return null;
      var name = sink;
      final list = await Process.run('pactl', ['list', 'sinks']);
      String? lastName;
      for (final line in (list.stdout as String).split('\n')) {
        final t = line.trim();
        if (t.startsWith('Name:')) lastName = t.substring(5).trim();
        if (t.startsWith('Description:') && lastName == sink) {
          name = t.substring(12).trim();
          break;
        }
      }
      return AudioOutput('pa:$sink', name, kindOf(sink));
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static String kindOf(String sink) {
    if (sink.startsWith('bluez')) return 'bluetooth';
    if (sink.contains('usb')) return 'usb';
    if (sink.contains('hdmi')) return 'hdmi';
    return 'pc';
  }

  @override
  void dispose() {
    _watch?.kill();
    _watch = null;
  }
}

/// Each output keeps its own sound: the equalizer, Realce and the 360°
/// that suit the phone's speaker are not the ones for good headphones or
/// for the car. When the output changes, its settings come back by
/// themselves. A new output starts with what was on, so nothing changes
/// until it is adjusted, and nothing extra is added on the way: with
/// everything off the sound goes out untouched.
class OutputProfiles extends ChangeNotifier {
  OutputProfiles(this.settings, this.sound, this.source);

  final SettingsService settings;
  final SoundService sound;
  final OutputSource? source;

  AudioOutput? _current;
  AudioOutput? get current => _current;
  bool get supported => source != null;

  StreamSubscription<void>? _sub;
  bool _restoring = false;

  Future<void> start() async {
    final s = source;
    if (s == null) return;
    sound.addListener(_save);
    _sub = s.changes.listen((_) => unawaited(refresh()));
    await refresh();
  }

  /// Asks again which output is in use, and swaps the sound if it changed.
  Future<void> refresh() async {
    final o = await source?.current();
    if (o == null) return;
    await use(o);
  }

  @visibleForTesting
  Future<void> use(AudioOutput o) async {
    final before = _current;
    if (before?.key == o.key) {
      if (before?.name != o.name) {
        _current = o;
        notifyListeners();
      }
      return;
    }
    _current = o;
    if (settings.soundByOutput) {
      if (before != null) {
        settings.setSoundProfile(before.key, sound.snapshot());
      }
      final saved = settings.soundProfile(o.key);
      if (saved != null) {
        _restoring = true;
        try {
          await sound.restore(saved);
        } finally {
          _restoring = false;
        }
      } else {
        settings.setSoundProfile(o.key, sound.snapshot());
      }
    }
    notifyListeners();
  }

  /// Every change of the sound is kept for the output in use.
  void _save() {
    final o = _current;
    if (o == null || _restoring || !settings.soundByOutput) return;
    settings.setSoundProfile(o.key, sound.snapshot());
  }

  @override
  void dispose() {
    sound.removeListener(_save);
    _sub?.cancel();
    source?.dispose();
    super.dispose();
  }
}
