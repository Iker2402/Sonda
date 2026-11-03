import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// A stretch of the result showing song [song]'s picture, from [srcStart]
/// seconds of its video.
class VisualCut {
  const VisualCut(this.song, this.outStart, this.outEnd, this.srcStart);
  final int song;
  final double outStart, outEnd, srcStart;
  double get length => outEnd - outStart;
}

/// The picture of one song in the fusion: its video, or else its cover (a
/// still), or nothing.
class FusionVisual {
  const FusionVisual({this.video, this.image});
  final String? video;
  final String? image;

  bool get isVideo => video != null;
  bool get isEmpty => video == null && image == null;
}

/// Everything needed to write the final file.
class FusionRenderJob {
  FusionRenderJob({
    required this.wavPath,
    required this.outPath,
    required this.visuals,
    required this.cuts,
    required this.durationSec,
    required this.workDir,
    this.width = 1280,
    this.height = 720,
  });

  /// The mixed sound.
  final String wavPath;

  /// .mp4 when any of the songs has a video, .m4a otherwise.
  final String outPath;

  /// Each song's picture.
  final List<FusionVisual> visuals;

  /// Whose picture shows when (and from where in its video).
  final List<VisualCut> cuts;
  final double durationSec;

  /// Where pieces of the picture can be written meanwhile.
  final String workDir;
  final int width, height;

  bool get hasVideo => visuals.any((v) => v.isVideo);
}

/// What was written: where, and with how much of the pictures ("full":
/// the pictures, "audio": no picture).
typedef FusionRenderResult = ({String path, String level});

/// Writes the fusion file: AAC sound, and H.264 video when any of the
/// songs has one, the picture following whose part is playing (a song
/// without video shows its cover).
///  - PC: libmpv's encoder (the libmpv shipped with Sonda): each piece of
///    picture cut to the same size first, then all of them joined.
///  - Android: Media3 Transformer (hardware encoders), in Kotlin; a phone
///    that cannot do the pictures gets only the sound.
Future<FusionRenderResult> renderFusionFile(
  FusionRenderJob job, {
  void Function(double done)? onProgress,
}) async {
  if (Platform.isMacOS || Platform.isIOS) {
    // The libmpv for Mac and iPhone only decodes (no encoders): the
    // session keeps the mixed WAV instead.
    throw UnsupportedError('sin codificador en este libmpv');
  }
  if (!Platform.isAndroid) {
    await _renderMpv(job, onProgress);
    return (path: job.outPath, level: job.hasVideo ? 'full' : 'audio');
  }
  final level = await _renderAndroid(job, onProgress);
  final out = File(job.outPath);
  if (!await out.exists() || await out.length() < 1000) {
    throw Exception('no se escribió el archivo');
  }
  if (level == 'audio' && job.outPath.toLowerCase().endsWith('.mp4')) {
    // Only sound in the end: name it as what it is.
    final m4a = '${job.outPath.substring(0, job.outPath.length - 4)}.m4a';
    await out.rename(m4a);
    return (path: m4a, level: level);
  }
  return (path: job.outPath, level: level);
}

/// Stops a render in progress: on Android through Transformer, on PC by
/// leaving a mark next to [outPath] that the encoder looks for.
Future<void> cancelFusionRender({String? outPath}) async {
  if (Platform.isAndroid) {
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (_) {}
    return;
  }
  if (outPath != null) {
    try {
      await File(_cancelMark(outPath)).writeAsString('');
    } catch (_) {}
  }
}

String _cancelMark(String outPath) => '$outPath.cancelar';

/// The pieces of picture, in order: whose file, from where, how long.
List<({String? path, bool video, double from, double length})> _pieces(
  FusionRenderJob job,
) {
  final out = <({String? path, bool video, double from, double length})>[];
  var t = 0.0;
  for (final c in job.cuts) {
    final v = c.song >= 0 && c.song < job.visuals.length
        ? job.visuals[c.song]
        : const FusionVisual();
    // Pieces meet exactly, whatever rounding the plan had.
    final length = c.outEnd - t;
    if (length < 0.02) continue;
    out.add((
      path: v.video ?? v.image,
      video: v.isVideo,
      from: v.isVideo ? max(0.0, c.srcStart + (t - c.outStart)) : 0.0,
      length: length,
    ));
    t = c.outEnd;
  }
  if (job.durationSec - t > 0.02) {
    final last = out.isEmpty ? null : out.removeLast();
    out.add((
      path: last?.path,
      video: last?.video ?? false,
      from: last?.from ?? 0,
      length: (last?.length ?? 0) + job.durationSec - t,
    ));
  }
  return out;
}

// ------------------------------------------------------------- Android

const _channel = MethodChannel('sonda/fusion');

Future<String> _renderAndroid(
  FusionRenderJob job,
  void Function(double)? onProgress,
) async {
  Timer? poll;
  if (onProgress != null) {
    poll = Timer.periodic(const Duration(milliseconds: 400), (_) async {
      try {
        final p = await _channel.invokeMethod<int>('progress');
        if (p != null && p >= 0) onProgress(p / 100);
      } catch (_) {}
    });
  }
  try {
    final level = await _channel.invokeMethod<String>('render', {
      'wav': job.wavPath,
      'output': job.outPath,
      'durationUs': (job.durationSec * 1e6).round(),
      'width': job.width,
      'height': job.height,
      if (job.hasVideo)
        'pieces': [
          for (final piece in _pieces(job))
            {
              'path': piece.path,
              'video': piece.video,
              'fromUs': (piece.from * 1e6).round(),
              'lengthUs': (piece.length * 1e6).round(),
            },
        ],
    });
    return level ?? 'full';
  } finally {
    poll?.cancel();
  }
}

// ----------------------------------------------------------------- PC

/// Filters that bring any picture to the frame: filling it (cropping what
/// sticks out), square pixels, 30 fps.
String _fill(int w, int h) =>
    'scale=$w:$h:force_original_aspect_ratio=increase,crop=$w:$h,'
    'setsar=1,fps=30,format=yuv420p';

/// A still: the cover whole over a blurred, enlarged copy of itself,
/// repeated for [seconds].
String stillGraph(int w, int h, double seconds) =>
    '[vid1]split[s1][s2];'
    '[s1]scale=$w:$h:force_original_aspect_ratio=increase,crop=$w:$h,'
    'boxblur=24:2,eq=brightness=-0.08[bg];'
    '[s2]scale=$w:$h:force_original_aspect_ratio=decrease[fg];'
    '[bg][fg]overlay=(W-w)/2:(H-h)/2,loop=loop=-1:size=1,'
    'setpts=N/30/TB,setsar=1,fps=30,format=yuv420p,'
    'trim=duration=${seconds.toStringAsFixed(3)}[vo]';

/// Joins the pieces (already the frame's size, [lengths] long each) under
/// the sound: each piece made exactly its length, then one after another.
String joinGraph(List<double> lengths, double duration) {
  String n(double v) => v.toStringAsFixed(3);
  final parts = <String>[];
  final names = StringBuffer();
  for (var i = 0; i < lengths.length; i++) {
    parts.add(
      '[vid${i + 1}]setpts=PTS-STARTPTS,'
      'tpad=stop_mode=clone:stop_duration=2,'
      'trim=duration=${n(lengths[i])},setpts=PTS-STARTPTS[p$i]',
    );
    names.write('[p$i]');
  }
  parts.add(
    '${names}concat=n=${lengths.length}:v=1:a=0,fps=30,'
    'tpad=stop_mode=clone:stop_duration=2,trim=duration=${n(duration)}[vo]',
  );
  parts.add('[aid1]anull[ao]');
  return parts.join(';');
}

Future<void> _renderMpv(
  FusionRenderJob job,
  void Function(double)? onProgress,
) async {
  final mark = File(_cancelMark(job.outPath));
  if (mark.existsSync()) mark.deleteSync();
  final made = <String>[];
  try {
    final pieces = job.hasVideo ? _pieces(job) : const [];
    // 1. Each piece cut and brought to the frame on its own.
    final files = <String>[];
    final share = pieces.isEmpty ? 0.0 : 0.5;
    var done = 0.0;
    final total = pieces.fold<double>(0, (a, p) => a + p.length);
    for (var i = 0; i < pieces.length; i++) {
      final piece = pieces[i];
      final out = p.join(job.workDir, 'trozo_$i.mp4');
      made.add(out);
      final common = <(String, String)>[
        ('o', out),
        ('of', 'mp4'),
        ('ovc', 'libx264'),
        ('ovcopts', 'preset=veryfast,crf=19'),
        ('aid', 'no'),
        ('audio', 'no'),
      ];
      String input;
      List<(String, String)> options;
      if (piece.path == null) {
        // No picture at all: a dark frame.
        input = 'av://lavfi:color=c=0x140c22:s=${job.width}x${job.height}:r=30';
        options = [...common, ('length', piece.length.toStringAsFixed(3))];
      } else if (piece.video) {
        input = piece.path!;
        options = [
          ...common,
          ('start', piece.from.toStringAsFixed(3)),
          ('length', (piece.length + 0.1).toStringAsFixed(3)),
          ('vf', 'lavfi=[${_fill(job.width, job.height)}]'),
        ];
      } else {
        input = piece.path!;
        options = [
          ...common,
          ('image-display-duration', 'inf'),
          (
            'lavfi-complex',
            stillGraph(job.width, job.height, piece.length + 0.1),
          ),
        ];
      }
      final error = await _encodeInIsolate(
        input,
        [...baseOptions, ...options],
        0,
        null,
        libmpvPath,
        cancelMark: mark.path,
      );
      if (error != null) throw Exception(error);
      files.add(out);
      done += piece.length;
      onProgress?.call(share * done / max(total, 1e-6));
    }

    // 2. The pieces joined under the sound.
    final port = ReceivePort();
    final sub = port.listen((m) {
      if (m is double) onProgress?.call(share + (1 - share) * m);
    });
    final options = <(String, String)>[
      ...baseOptions,
      ('ytdl', 'no'),
      ('osc', 'no'),
      ('input-default-bindings', 'no'),
      ('o', job.outPath),
      ('of', 'mp4'),
      ('oac', 'aac'),
      ('oacopts', 'b=256k'),
    ];
    if (files.isNotEmpty) {
      options.addAll([
        ('ovc', 'libx264'),
        ('ovcopts', 'preset=veryfast,crf=21'),
        // One by one: a list in a single option would break on paths with
        // the separator (';' on Windows, ':' elsewhere) in them.
        for (final f in files) ('external-files-append', f),
        (
          'lavfi-complex',
          joinGraph([for (final x in pieces) x.length], job.durationSec),
        ),
      ]);
    } else {
      options.add(('vid', 'no'));
    }
    try {
      final error = await _encodeInIsolate(
        job.wavPath,
        options,
        job.durationSec,
        port.sendPort,
        libmpvPath,
        cancelMark: mark.path,
      );
      if (error != null) throw Exception(error);
    } finally {
      await sub.cancel();
      port.close();
    }
    final out = File(job.outPath);
    if (!await out.exists() || await out.length() < 1000) {
      throw Exception('mpv no escribió el archivo');
    }
  } finally {
    for (final f in made) {
      try {
        File(f).deleteSync();
      } catch (_) {}
    }
  }
}

final class _MpvEvent extends Struct {
  @Int32()
  external int eventId;
  @Int32()
  external int error;
  @Uint64()
  external int replyUserdata;
  external Pointer<Void> data;
}

final class _MpvEndFile extends Struct {
  @Int32()
  external int reason;
  @Int32()
  external int error;
}

/// Where libmpv is, when not where the system looks (tests).
String? libmpvPath;

/// Options every encoding instance gets: nothing from the user's mpv.
const baseOptions = <(String, String)>[
  ('config', 'no'),
  ('terminal', 'no'),
  ('load-scripts', 'no'),
  ('msg-level', 'all=error'),
];

/// Runs libmpv in encoding mode on [input] with [options] (for tests that
/// need to make media files). Returns null when done, or the error.
Future<String?> encodeWithMpv(
  String input,
  List<(String, String)> options, {
  double duration = 0,
}) {
  final port = ReceivePort();
  return _encodeInIsolate(
    input,
    [...baseOptions, ...options],
    duration,
    port.sendPort,
    libmpvPath,
  ).whenComplete(port.close);
}

/// Its own function so the isolate's closure holds only these values (a
/// closure takes the variables of the whole function it is written in).
Future<String?> _encodeInIsolate(
  String input,
  List<(String, String)> options,
  double duration,
  SendPort? progress,
  String? lib, {
  String? cancelMark,
}) => Isolate.run(
  () => _encode(input, options, duration, progress, lib, cancelMark),
);

DynamicLibrary _openMpv(String? path) {
  if (path != null) return DynamicLibrary.open(path);
  if (Platform.isWindows) return DynamicLibrary.open('libmpv-2.dll');
  if (Platform.isMacOS || Platform.isIOS) {
    return DynamicLibrary.open('Mpv.framework/Mpv');
  }
  for (final name in ['libmpv.so.2', 'libmpv.so.1', 'libmpv.so']) {
    try {
      return DynamicLibrary.open(name);
    } catch (_) {}
  }
  return DynamicLibrary.open('libmpv.so');
}

/// Runs in its own isolate: a libmpv instance of its own in encoding mode.
/// Returns null when done, or what went wrong.
String? _encode(
  String input,
  List<(String, String)> options,
  double duration,
  SendPort? progress,
  String? libPath,
  String? cancelMark,
) {
  final lib = _openMpv(libPath);
  final create = lib
      .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
        'mpv_create',
      );
  final setOption = lib
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
      >('mpv_set_option_string');
  final initialize = lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('mpv_initialize');
  final command = lib
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Pointer<Utf8>>),
        int Function(Pointer<Void>, Pointer<Pointer<Utf8>>)
      >('mpv_command');
  final waitEvent = lib
      .lookupFunction<
        Pointer<_MpvEvent> Function(Pointer<Void>, Double),
        Pointer<_MpvEvent> Function(Pointer<Void>, double)
      >('mpv_wait_event');
  final getString = lib
      .lookupFunction<
        Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>),
        Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)
      >('mpv_get_property_string');
  final free = lib
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('mpv_free');
  final destroy = lib
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('mpv_terminate_destroy');
  final errorString = lib
      .lookupFunction<
        Pointer<Utf8> Function(Int32),
        Pointer<Utf8> Function(int)
      >('mpv_error_string');

  final ctx = create();
  if (ctx == nullptr) return 'mpv_create';
  final arena = Arena();
  try {
    int run(List<String> words) {
      final args = arena<Pointer<Utf8>>(words.length + 1);
      for (var i = 0; i < words.length; i++) {
        args[i] = words[i].toNativeUtf8(allocator: arena);
      }
      args[words.length] = nullptr;
      return command(ctx, args);
    }

    // "name-append" adds one item to a list option (with change-list, once
    // running: the option setter does not take the suffix).
    final appends = <(String, String)>[];
    for (final (key, value) in options) {
      if (key.endsWith('-append')) {
        appends.add((key.substring(0, key.length - 7), value));
        continue;
      }
      final r = setOption(
        ctx,
        key.toNativeUtf8(allocator: arena),
        value.toNativeUtf8(allocator: arena),
      );
      if (r < 0) return 'opción $key: ${errorString(r).toDartString()}';
    }
    final r = initialize(ctx);
    if (r < 0) return 'mpv_initialize: ${errorString(r).toDartString()}';
    for (final (key, value) in appends) {
      final c = run(['change-list', key, 'append', value]);
      if (c < 0) return 'opción $key: ${errorString(c).toDartString()}';
    }
    final c = run(['loadfile', input]);
    if (c < 0) return 'loadfile: ${errorString(c).toDartString()}';
    final timePos = 'time-pos'.toNativeUtf8(allocator: arena);
    var loaded = false;
    while (true) {
      final ev = waitEvent(ctx, 0.5);
      final id = ev.ref.eventId;
      if (id == 8) loaded = true; // MPV_EVENT_FILE_LOADED
      if (id == 7) {
        // MPV_EVENT_END_FILE
        final end = ev.ref.data.cast<_MpvEndFile>().ref;
        if (end.reason == 4) {
          // MPV_END_FILE_REASON_ERROR
          return 'error al codificar: ${errorString(end.error).toDartString()}';
        }
        if (!loaded) return 'no se pudo abrir el sonido mezclado';
        break;
      }
      if (id == 1) break; // MPV_EVENT_SHUTDOWN
      if (cancelMark != null && File(cancelMark).existsSync()) {
        return 'cancelado';
      }
      final s = getString(ctx, timePos);
      if (s != nullptr) {
        final t = double.tryParse(s.toDartString());
        free(s.cast());
        if (t != null && duration > 0) {
          progress?.send((t / duration).clamp(0.0, 1.0));
        }
      }
    }
    return null;
  } finally {
    // Also finishes writing the file.
    destroy(ctx);
    arena.releaseAll();
  }
}
