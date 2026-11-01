import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

import 'fusion_plan.dart';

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
    required this.a,
    required this.b,
    required this.plan,
    required this.weights,
    required this.stepSec,
    this.width = 1280,
    this.height = 720,
  });

  /// The mixed sound (see mixFusionToWav).
  final String wavPath;

  /// .mp4 when any of the two has a video, .m4a otherwise.
  final String outPath;
  final FusionVisual a, b;
  final FusionPlan plan;

  /// How much of the second song's picture shows, every [stepSec].
  final Float32List weights;
  final double stepSec;
  final int width, height;

  bool get hasVideo => a.isVideo || b.isVideo;
}

/// What was written: where, and with how much of the pictures ("full":
/// both, "base": only one, "audio": no picture).
typedef FusionRenderResult = ({String path, String level});

/// Writes the fusion file: AAC sound, and H.264 video when any of the two
/// songs has one (the other one's cover stands in for its video).
///  - PC: libmpv's encoder (the libmpv shipped with Sonda), with ffmpeg
///    filters doing the picture mix.
///  - Android: Media3 Transformer (hardware encoders), in Kotlin; a phone
///    that cannot mix the pictures gets one picture, or only the sound.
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

// ------------------------------------------------------------- Android

const _channel = MethodChannel('sonda/fusion');

Future<String> _renderAndroid(
  FusionRenderJob job,
  void Function(double)? onProgress,
) async {
  final plan = job.plan;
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
      // Two covers and no video: only the sound (like on PC).
      if (job.hasVideo) ...{
        'videoA': job.a.video,
        'imageA': job.a.image,
        'videoB': job.b.video,
        'imageB': job.b.image,
      },
      'durationUs': (plan.durationSec * 1e6).round(),
      'offsetUs': (plan.offsetSec * 1e6).round(),
      'bStartUs': (plan.bStart * 1e6).round(),
      'bEndUs': (plan.bEnd * 1e6).round(),
      'speedB': plan.speedB,
      'weights': job.weights,
      'stepUs': (job.stepSec * 1e6).round(),
      'width': job.width,
      'height': job.height,
    });
    return level ?? 'full';
  } finally {
    poll?.cancel();
  }
}

// ----------------------------------------------------------------- PC

/// The libmpv filter graph for the picture. Inputs: [vid1] is the base
/// song's video or cover, [vid2] the second's; [aid1] the mixed sound.
String fusionFilterGraph(FusionRenderJob job) {
  final w = job.width, h = job.height;
  final d = job.plan.durationSec.toStringAsFixed(3);
  String n(double v) => v.toStringAsFixed(4);
  // Fill the frame (cropping what sticks out), square pixels, 30 fps.
  final fill =
      'scale=$w:$h:force_original_aspect_ratio=increase,crop=$w:$h,'
      'setsar=1,fps=30,format=yuv420p';
  // A still: the cover over a blurred, enlarged copy of itself, repeated.
  final still =
      'split[s1][s2];'
      '[s1]scale=$w:$h:force_original_aspect_ratio=increase,crop=$w:$h,'
      'boxblur=24:2,eq=brightness=-0.08[bg];'
      '[s2]scale=$w:$h:force_original_aspect_ratio=decrease[fg];'
      '[bg][fg]overlay=(W-w)/2:(H-h)/2,loop=loop=-1:size=1,'
      'setpts=N/30/TB,setsar=1,fps=30,format=yuv420p';
  final tail = 'tpad=stop_mode=clone:stop_duration=$d,trim=duration=$d';

  String chain(
    String input,
    FusionVisual v,
    String out, {
    bool second = false,
  }) {
    if (v.isEmpty) {
      return 'color=c=0x140c22:s=${w}x$h:r=30,format=yuv420p,'
          'trim=duration=$d[$out]';
    }
    if (!v.isVideo) return '[$input]$still[${out}s];[${out}s]$tail[$out]';
    if (!second) return '[$input]$fill,$tail[$out]';
    // The second song's video at its speed and place in the result.
    final p = job.plan;
    final parts = <String>[];
    if (p.offsetSec < 0) parts.add('trim=start=${n(-p.offsetSec * p.speedB)}');
    parts.add('setpts=(PTS-STARTPTS)/${n(p.speedB)}');
    if (p.offsetSec > 0) {
      parts.add('tpad=start_duration=${n(p.offsetSec)}:color=black');
    }
    return '[$input]${parts.join(',')},$fill,$tail[$out]';
  }

  // Opacity of the base's picture over the second's, changed in time.
  final cmds = StringBuffer();
  var last = -1.0;
  for (var i = 0; i < job.weights.length; i++) {
    final op = 1 - job.weights[i];
    if (last >= 0 && (op - last).abs() < 0.01) continue;
    last = op;
    if (cmds.isNotEmpty) cmds.write(';');
    cmds.write('${n(i * job.stepSec)} blend all_opacity ${n(op)}');
  }
  if (cmds.isEmpty) cmds.write('0 blend all_opacity 1');

  final inA = 'vid1', inB = job.a.isEmpty ? 'vid1' : 'vid2';
  return [
    chain(inA, job.a, 'va0'),
    '[va0]sendcmd=c=\'$cmds\'[va]',
    chain(inB, job.b, 'vb', second: true),
    '[va][vb]blend=all_mode=normal:all_opacity=1,format=yuv420p[vo]',
    '[aid1]anull[ao]',
  ].join(';');
}

Future<void> _renderMpv(
  FusionRenderJob job,
  void Function(double)? onProgress,
) async {
  final port = ReceivePort();
  final sub = port.listen((m) {
    if (m is double) onProgress?.call(m);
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
  if (job.hasVideo) {
    options.addAll([
      ('ovc', 'libx264'),
      ('ovcopts', 'preset=veryfast,crf=21'),
      // One by one: a list in a single option would break on paths with
      // the separator (';' on Windows, ':' elsewhere) in them.
      if (!job.a.isEmpty)
        ('external-files-append', job.a.video ?? job.a.image!),
      if (!job.b.isEmpty)
        ('external-files-append', job.b.video ?? job.b.image!),
      ('lavfi-complex', fusionFilterGraph(job)),
    ]);
  } else {
    options.add(('vid', 'no'));
  }
  final mark = File(_cancelMark(job.outPath));
  if (mark.existsSync()) mark.deleteSync();
  try {
    final error = await _encodeInIsolate(
      job.wavPath,
      options,
      job.plan.durationSec,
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
  SendPort progress,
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
  SendPort progress,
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
          progress.send((t / duration).clamp(0.0, 1.0));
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
