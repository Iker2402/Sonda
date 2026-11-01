import 'dart:io';

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mk;

import 'mpv_tuning.dart';

class PcmResult {
  const PcmResult(this.path, this.sampleRate);
  final String path;
  final int sampleRate;
}

/// Decodes any supported song/video to mono 16-bit PCM in a temporary file
/// so the spectrum can be analysed. Platform specific:
///  - Android: MediaCodec via a small Kotlin helper (fast, no extra libs).
///  - Windows/Linux: libmpv (already shipped for audio) writing a WAV with
///    `--ao=pcm --untimed`, which decodes much faster than real time.
class PcmDecoder {
  static const _channel = MethodChannel('sonda/pcm');
  static const targetRate = 22050;

  static Future<PcmResult> decode(String mediaPath, String outPath) async {
    if (Platform.isAndroid) {
      final rate = await _channel.invokeMethod<int>('decode', {
        'input': mediaPath,
        'output': outPath,
      });
      if (rate == null || rate <= 0) {
        throw Exception('decoder returned no data');
      }
      return PcmResult(outPath, rate);
    }
    return _decodeWithMpv(mediaPath, outPath);
  }

  /// One part of the file, mono 16-bit at the file's own sample rate (the
  /// quality check needs the top octave).
  static Future<PcmResult> decodeSegment(
    String mediaPath,
    String outPath, {
    required int startMs,
    required int durationMs,
  }) async {
    if (Platform.isAndroid) {
      final rate = await _channel.invokeMethod<int>('decodeSegment', {
        'input': mediaPath,
        'output': outPath,
        'startMs': startMs,
        'durationMs': durationMs,
      });
      if (rate == null || rate <= 0) {
        throw Exception('decoder returned no data');
      }
      return PcmResult(outPath, rate);
    }
    return _decodeWithMpv(
      mediaPath,
      outPath,
      rate: null,
      startMs: startMs,
      durationMs: durationMs,
    );
  }

  /// The whole file as 16-bit interleaved stereo, for the fusion: raw at
  /// the file's own rate on Android, a 44.1 kHz WAV on PC.
  static Future<PcmResult> decodeStereo(
    String mediaPath,
    String outPath,
  ) async {
    if (Platform.isAndroid) {
      final rate = await _channel.invokeMethod<int>('decodeStereo', {
        'input': mediaPath,
        'output': outPath,
      });
      if (rate == null || rate <= 0) {
        throw Exception('decoder returned no data');
      }
      return PcmResult(outPath, rate);
    }
    return _decodeWithMpv(mediaPath, outPath, rate: 44100, stereo: true);
  }

  /// Desktop only: a 16-bit mono WAV at [rate] Hz (what Whisper wants).
  static Future<PcmResult> decodeWav(
    String mediaPath,
    String outPath, {
    int rate = 16000,
  }) => _decodeWithMpv(mediaPath, outPath, rate: rate);

  static Future<PcmResult> _decodeWithMpv(
    String input,
    String outPath, {
    int? rate = targetRate,
    int startMs = 0,
    int durationMs = 0,
    bool stereo = false,
  }) async {
    final p = mk.Player(
      configuration: const mk.PlayerConfiguration(vo: 'null', muted: true),
    );
    final np = p.platform as mk.NativePlayer;
    try {
      await tuneMpv(p);
      await np.setProperty('vid', 'no');
      await np.setProperty('ao', 'pcm');
      await np.setProperty('ao-pcm-file', outPath);
      await np.setProperty('ao-pcm-waveheader', 'yes');
      await np.setProperty('untimed', 'yes');
      await np.setProperty('audio-channels', stereo ? 'stereo' : 'mono');
      await np.setProperty('audio-format', 's16');
      if (rate != null) await np.setProperty('audio-samplerate', '$rate');
      if (startMs > 0) {
        await np.setProperty('start', (startMs / 1000).toStringAsFixed(3));
      }
      if (durationMs > 0) {
        await np.setProperty('length', (durationMs / 1000).toStringAsFixed(3));
      }
      await np.setProperty('mute', 'no');
      await np.setProperty('volume', '100');
      final done = p.stream.completed.firstWhere((c) => c);
      await p.open(mk.Media(input), play: true);
      await done.timeout(const Duration(minutes: 5));
    } finally {
      await p.dispose();
    }
    final f = File(outPath);
    if (!await f.exists() || await f.length() < 1000) {
      throw Exception('mpv produced no audio');
    }
    return PcmResult(outPath, rate ?? _wavRate(f));
  }

  /// Sample rate written in a WAV header (44.1 kHz when unreadable).
  static int _wavRate(File f) {
    try {
      final raf = f.openSync();
      try {
        final h = raf.readSync(28);
        if (h.length < 28) return 44100;
        return h[24] | h[25] << 8 | h[26] << 16 | h[27] << 24;
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return 44100;
    }
  }
}
