import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mk;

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
}
