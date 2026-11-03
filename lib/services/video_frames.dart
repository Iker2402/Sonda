import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:path/path.dart' as p;

import 'fusion/fusion_render.dart' show encodeWithMpv;
import 'media_processing.dart';
import 'mpv_tuning.dart';

/// Grabs a handful of still frames (JPEG) spread over a video, to pick a
/// cover from them.
///
///  - Android: MediaMetadataRetriever (Kotlin, channel `sonda/media`).
///  - Windows/Linux: libmpv with no video output, paused, seeking from
///    frame to frame and taking a screenshot of each.
class VideoFrames {
  static const _channel = MethodChannel('sonda/media');

  /// Frames from 10 % to 90 % of the video (intros and credits are often
  /// dark or plain text).
  static Future<List<Uint8List>> grab(String path, {int count = 8}) async {
    try {
      if (Platform.isAndroid) {
        final list = await _channel.invokeListMethod<Uint8List>('frames', {
          'input': path,
          'count': count,
        });
        return list ?? const [];
      }
      return await _grabWithMpv(path, count);
    } catch (e) {
      debugPrint('video frames: $e');
      return const [];
    }
  }

  /// Frames to pick a cover from, in two passes: first a quick look at
  /// [candidates] frames spread over the video; then, around the best two,
  /// exact frames a little before and after. The first look lands on
  /// keyframes, which are often the first frame of a shot, still in the
  /// cut or the fade, so the better moment of the same shot is usually
  /// just next to it. [durationMs] is the length of the video (0 when
  /// unknown: then only the first pass).
  static Future<List<Uint8List>> coverCandidates(
    String path,
    int durationMs, {
    int candidates = 16,
  }) async {
    final frames = await grab(path, count: candidates);
    // The times of the frames are only known when none was skipped.
    if (durationMs <= 0 || frames.length != candidates) return frames;
    try {
      final scores = await scoreVideoFrames(frames);
      final order = List.generate(frames.length, (i) => i)
        ..sort((a, b) => scores[b].compareTo(scores[a]));
      final pool = [for (final i in order.take(3)) frames[i]];
      final grabber = FrameGrabber(path);
      try {
        for (final i in order.take(2)) {
          final t = (durationMs * (0.1 + 0.8 * (i + 0.5) / candidates)).round();
          for (final d in const [-700, 0, 700]) {
            final ms = (t + d).clamp(0, durationMs);
            final shot = await grabber.at(Duration(milliseconds: ms));
            if (shot != null) pool.add(shot);
          }
        }
      } finally {
        grabber.dispose();
      }
      return pool;
    } catch (e) {
      debugPrint('cover candidates: $e');
      return frames;
    }
  }

  static Future<List<Uint8List>> _grabWithMpv(String path, int count) async {
    final p = mk.Player(
      configuration: const mk.PlayerConfiguration(vo: 'null', muted: true),
    );
    final np = p.platform as mk.NativePlayer;
    final out = <Uint8List>[];
    try {
      // media_kit turns video decoding off unless a VideoController is
      // attached; screenshots need it on.
      await tuneMpv(p);
      await np.setProperty('vid', 'auto');
      await np.setProperty('aid', 'no');
      await np.setProperty('hr-seek', 'no');
      await p.open(mk.Media(path), play: false);
      final duration = await p.stream.duration
          .firstWhere((d) => d > Duration.zero)
          .timeout(const Duration(seconds: 10));
      for (var i = 0; i < count; i++) {
        final f = 0.1 + 0.8 * (i + 0.5) / count;
        await p.seek(duration * f);
        // Give mpv time to decode the frame at the new position.
        await Future<void>.delayed(const Duration(milliseconds: 350));
        final shot = await p.screenshot(format: 'image/jpeg');
        if (shot != null && shot.isNotEmpty) out.add(shot);
      }
    } finally {
      await p.dispose();
    }
    return out;
  }

  /// One exact frame of [path] at [at], as JPEG. For grabbing several
  /// frames of the same video use a [FrameGrabber] instead.
  static Future<Uint8List?> grabAt(String path, Duration at) async {
    final g = FrameGrabber(path);
    try {
      return await g.at(at);
    } finally {
      g.dispose();
    }
  }

  /// The frame of [path] at [at] for a cover chosen by hand (PNG on the
  /// PC, JPEG on Android). On the PC libmpv decodes it in encoding mode,
  /// straight from the file to an image: the screenshot of a paused player
  /// can come back as a frame that is not the one asked for on some
  /// builds, and here the frame has to be exactly the one chosen. Falls
  /// back to [grabAt].
  static Future<Uint8List?> exactFrame(String path, Duration at) async {
    if (Platform.isAndroid) return grabAt(path, at);
    Directory? dir;
    try {
      dir = await Directory.systemTemp.createTemp('sonda_fotograma');
      final out = p.join(dir.path, 'fotograma.png');
      final error = await encodeWithMpv(path, [
        ('o', out),
        ('of', 'image2'),
        ('ovc', 'png'),
        ('frames', '1'),
        ('start', (at.inMicroseconds / 1e6).toStringAsFixed(3)),
        ('hr-seek', 'yes'),
        ('aid', 'no'),
        ('audio', 'no'),
        ('sid', 'no'),
      ]);
      final f = File(out);
      if (error == null && await f.exists() && await f.length() > 0) {
        return await f.readAsBytes();
      }
      debugPrint('exact frame at $at: ${error ?? 'nothing written'}');
    } catch (e) {
      debugPrint('exact frame at $at: $e');
    } finally {
      try {
        await dir?.delete(recursive: true);
      } catch (_) {}
    }
    return grabAt(path, at);
  }
}

/// Exact frames of one video on demand (the frame picker). On the PC one
/// paused libmpv player stays open between frames, so moving the slider
/// does not open the file again every time.
class FrameGrabber {
  FrameGrabber(this.path);
  final String path;

  mk.Player? _p;
  Future<void>? _opening;
  bool _disposed = false;

  Future<Uint8List?> at(Duration t) async {
    if (_disposed) return null;
    try {
      if (Platform.isAndroid) {
        return await VideoFrames._channel.invokeMethod<Uint8List>('frameAt', {
          'input': path,
          'ms': t.inMilliseconds,
        });
      }
      final p = await _player();
      if (p == null || _disposed) return null;
      await p.seek(t);
      // Wait until mpv has really reached the frame (hr-seek decodes from
      // the previous keyframe), then a moment for it to be drawn.
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (!_disposed &&
          DateTime.now().isBefore(deadline) &&
          (p.state.position - t).inMilliseconds.abs() > 80) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (_disposed) return null;
      final shot = await p.screenshot(format: 'image/jpeg');
      return shot == null || shot.isEmpty ? null : shot;
    } catch (e) {
      debugPrint('frame at $t: $e');
      return null;
    }
  }

  Future<mk.Player?> _player() async {
    if (_p == null) {
      final p = mk.Player(
        configuration: const mk.PlayerConfiguration(vo: 'null', muted: true),
      );
      _p = p;
      _opening = () async {
        final np = p.platform as mk.NativePlayer;
        await tuneMpv(p);
        await np.setProperty('vid', 'auto');
        await np.setProperty('aid', 'no');
        await np.setProperty('hr-seek', 'yes');
        await p.open(mk.Media(path), play: false);
        await p.stream.duration
            .firstWhere((d) => d > Duration.zero)
            .timeout(const Duration(seconds: 10));
      }();
    }
    await _opening;
    return _disposed ? null : _p;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final p = _p;
    _p = null;
    if (p != null) {
      // Let a pending open finish before tearing the player down.
      (_opening ?? Future<void>.value())
          .catchError((_) {})
          .whenComplete(p.dispose);
    }
  }
}
