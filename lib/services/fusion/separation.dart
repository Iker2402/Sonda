import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'fusion_engine.dart';
import 'stem_stats.dart';

export 'stem_stats.dart';

/// Splitting a song into its voice and its music, on the device, with
/// sherpa-onnx (onnxruntime) through its C API: Spleeter (fast) or an
/// MDX-Net model from Ultimate Vocal Remover (better, much slower and
/// heavier).
///
/// The song goes through in chunks (see [separationChunk]) with some
/// sound on each side, so memory stays bounded, there is progress and it
/// can be stopped; the chunks meet with a one-second crossfade, inside the
/// part both chunks heard with context.

/// What the separation needs of a model, as plain values (it travels to
/// another isolate).
class SeparatorFiles {
  const SeparatorFiles.spleeter({required this.vocals, required this.music})
    : uvr = null,
      uvrVocalsFirst = true;

  const SeparatorFiles.uvr(String model, {this.uvrVocalsFirst = true})
    : uvr = model,
      vocals = null,
      music = null;

  final String? vocals, music, uvr;

  /// UVR models name their first output after what they were trained on:
  /// the voice for vocal models, the music for instrumental ones.
  final bool uvrVocalsFirst;

  bool get isSpleeter => uvr == null;

  Map<String, dynamic> toJson() => {
    'vocals': vocals,
    'music': music,
    'uvr': uvr,
    'uvrVocalsFirst': uvrVocalsFirst,
  };

  static SeparatorFiles fromJson(Map<String, dynamic> j) => j['uvr'] != null
      ? SeparatorFiles.uvr(
          j['uvr'] as String,
          uvrVocalsFirst: j['uvrVocalsFirst'] as bool? ?? true,
        )
      : SeparatorFiles.spleeter(
          vocals: j['vocals'] as String,
          music: j['music'] as String,
        );
}

/// Where the native library is (tests); null: next to the app.
String? sherpaLibPath =
    Platform.environment['SONDA_SHERPA_LIB']?.isNotEmpty == true
    ? Platform.environment['SONDA_SHERPA_LIB']
    : null;

DynamicLibrary openSherpa([String? path]) {
  path ??= sherpaLibPath;
  if (path != null) path = File(path).absolute.path;
  if (Platform.isWindows) {
    // Windows looks for onnxruntime.dll next to the program first, but a
    // test runs from elsewhere, and System32 may have an older one of its
    // own: load ours by its full path first, so it is the one used.
    final dir = path != null
        ? File(path).parent.path
        : File(Platform.resolvedExecutable).parent.path;
    final ort = '$dir${Platform.pathSeparator}onnxruntime.dll';
    if (File(ort).existsSync()) DynamicLibrary.open(ort);
    return DynamicLibrary.open(
      path ?? '$dir${Platform.pathSeparator}sherpa-onnx-c-api.dll',
    );
  }
  if (path != null) return DynamicLibrary.open(path);
  if (Platform.isMacOS || Platform.isIOS) return _openSherpaApple();
  return DynamicLibrary.open('libsherpa-onnx-c-api.so');
}

/// On Mac and iPhone the plugin's library is linked into the app, so it is
/// usually loaded already; otherwise it is in the app's Frameworks folder.
DynamicLibrary _openSherpaApple() {
  const symbol = 'SherpaOnnxOfflineSourceSeparationProcess';
  final self = DynamicLibrary.process();
  if (self.providesSymbol(symbol)) return self;
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final candidates = Platform.isIOS
      ? [
          'SherpaOnnxC.framework/SherpaOnnxC',
          '$exeDir/Frameworks/SherpaOnnxC.framework/SherpaOnnxC',
        ]
      : [
          '$exeDir/../Frameworks/libsherpa-onnx-c-api.dylib',
          '$exeDir/../Frameworks/sherpa_onnx_macos.framework/'
              'Versions/A/Frameworks/libsherpa-onnx-c-api.dylib',
          'libsherpa-onnx-c-api.dylib',
        ];
  Object? error;
  for (final c in candidates) {
    try {
      return DynamicLibrary.open(c);
    } catch (e) {
      error = e;
    }
  }
  throw error ?? StateError('sherpa-onnx no está en la app');
}

/// Whether this device has the separation library (not on 32-bit phones).
bool separationAvailable() {
  try {
    final lib = openSherpa();
    return lib.providesSymbol('SherpaOnnxOfflineSourceSeparationProcess');
  } catch (_) {
    return false;
  }
}

/// Splits the song in [pcmPath] (16-bit stereo, raw at [rate] or WAV)
/// into [voicePath] and [musicPath] (16-bit stereo raw at
/// [separationRate]), in a background isolate. [onProgress] gets 0..1.
/// Stops early, deleting both, when a file [cancelMark] appears; returns
/// null then.
Future<StemStats?> separateSong({
  required String pcmPath,
  required int rate,
  required SeparatorFiles model,
  required String voicePath,
  required String musicPath,
  String? cancelMark,
  int? threads,
  void Function(double done)? onProgress,
}) async {
  final port = ReceivePort();
  final sub = port.listen((m) {
    if (m is double) onProgress?.call(m);
  });
  try {
    final j = await _separateInIsolate(
      pcmPath,
      rate,
      model.toJson(),
      voicePath,
      musicPath,
      cancelMark,
      threads ?? defaultSeparationThreads(),
      sherpaLibPath,
      port.sendPort,
    );
    return j == null ? null : StemStats.fromJson(j);
  } finally {
    await sub.cancel();
    port.close();
  }
}

/// Threads for onnxruntime: about one per physical core, up to 8 (4 on
/// phones, where the rest are slow cores).
int defaultSeparationThreads() {
  final n = Platform.numberOfProcessors;
  if (Platform.isAndroid || Platform.isIOS) return n.clamp(1, 4);
  if (n <= 4) return n;
  return (n ~/ 2).clamp(4, 8);
}

/// Its own function so the isolate's closure holds only these values.
Future<Map<String, dynamic>?> _separateInIsolate(
  String pcmPath,
  int rate,
  Map<String, dynamic> model,
  String voicePath,
  String musicPath,
  String? cancelMark,
  int threads,
  String? libPath,
  SendPort send,
) => Isolate.run(
  () => separateNow(
    pcm: StereoPcm.read(pcmPath, rate),
    model: SeparatorFiles.fromJson(model),
    voicePath: voicePath,
    musicPath: musicPath,
    cancelMark: cancelMark,
    threads: threads,
    libPath: libPath,
    onProgress: send.send,
  )?.toJson(),
);

// ------------------------------------------------------------ the C API

final class _SpleeterConfig extends Struct {
  external Pointer<Utf8> vocals;
  external Pointer<Utf8> accompaniment;
}

final class _UvrConfig extends Struct {
  external Pointer<Utf8> model;
}

final class _ModelConfig extends Struct {
  external _SpleeterConfig spleeter;
  external _UvrConfig uvr;
  @Int32()
  external int numThreads;
  @Int32()
  external int debug;
  external Pointer<Utf8> provider;
}

final class _Config extends Struct {
  external _ModelConfig model;
}

final class _Stem extends Struct {
  external Pointer<Pointer<Float>> samples;
  @Int32()
  external int numChannels;
  @Int32()
  external int n;
}

final class _Output extends Struct {
  external Pointer<_Stem> stems;
  @Int32()
  external int numStems;
  @Int32()
  external int sampleRate;
}

class _Sherpa {
  _Sherpa(DynamicLibrary lib)
    : create = lib
          .lookupFunction<
            Pointer<Void> Function(Pointer<_Config>),
            Pointer<Void> Function(Pointer<_Config>)
          >('SherpaOnnxCreateOfflineSourceSeparation'),
      destroy = lib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('SherpaOnnxDestroyOfflineSourceSeparation'),
      process = lib
          .lookupFunction<
            Pointer<_Output> Function(
              Pointer<Void>,
              Pointer<Pointer<Float>>,
              Int32,
              Int32,
              Int32,
            ),
            Pointer<_Output> Function(
              Pointer<Void>,
              Pointer<Pointer<Float>>,
              int,
              int,
              int,
            )
          >('SherpaOnnxOfflineSourceSeparationProcess'),
      destroyOutput = lib
          .lookupFunction<
            Void Function(Pointer<_Output>),
            void Function(Pointer<_Output>)
          >('SherpaOnnxDestroySourceSeparationOutput');

  final Pointer<Void> Function(Pointer<_Config>) create;
  final void Function(Pointer<Void>) destroy;
  final Pointer<_Output> Function(
    Pointer<Void>,
    Pointer<Pointer<Float>>,
    int,
    int,
    int,
  )
  process;
  final void Function(Pointer<_Output>) destroyOutput;
}

/// Seconds of each chunk that count, and of sound heard on each side.
/// The models keep in memory everything they work on at once, so chunks
/// are as short as each allows without wasting much: Spleeter, with 16 s
/// chunks, peaks at about 500 MB (with 24 s, almost twice that); UVR works
/// in steps under 6 s and each one held at once takes over 1 GB, so its
/// chunks are 5 s (one step), of which 3 count.
({int core, int context}) separationChunk(SeparatorFiles model) =>
    model.isSpleeter ? (core: 12, context: 2) : (core: 3, context: 1);

/// Half the crossfade where two chunks meet, in frames.
const _blend = separationRate ~/ 2;

/// The separation itself, on the calling thread (call it from an
/// isolate). Null when cancelled.
StemStats? separateNow({
  required StereoPcm pcm,
  required SeparatorFiles model,
  required String voicePath,
  required String musicPath,
  String? cancelMark,
  int threads = 2,
  String? libPath,
  void Function(double done)? onProgress,
}) {
  final api = _Sherpa(openSherpa(libPath));
  final strings = <Pointer<Utf8>>[];
  Pointer<Utf8> str(String? s) {
    final ptr = (s ?? '').toNativeUtf8();
    strings.add(ptr);
    return ptr;
  }

  final cfg = calloc<_Config>();
  cfg.ref.model.spleeter.vocals = str(model.vocals);
  cfg.ref.model.spleeter.accompaniment = str(model.music);
  cfg.ref.model.uvr.model = str(model.uvr);
  cfg.ref.model.numThreads = threads;
  cfg.ref.model.debug = 0;
  cfg.ref.model.provider = str('cpu');
  final engine = api.create(cfg);
  calloc.free(cfg);
  for (final s in strings) {
    calloc.free(s);
  }
  if (engine == nullptr) {
    throw Exception('no se pudo cargar el modelo de separación');
  }

  final rate = pcm.rate;
  final inFrames = pcm.frames;
  // Whole seconds: a chunk that starts on a whole second of the song
  // starts on a whole frame both at the song's rate and at 44.1 kHz, so
  // when the library resamples, every chunk lines up with the next.
  final seconds = (inFrames / rate).ceil();
  final outFrames = (inFrames * separationRate / rate).round();
  final (:core, :context) = separationChunk(model);
  final chunks = max(1, (seconds / core).ceil());
  final chunkIn = (core + 2 * context) * rate;
  final bufL = calloc<Float>(chunkIn), bufR = calloc<Float>(chunkIn);
  final chans = calloc<Pointer<Float>>(2);
  chans[0] = bufL;
  chans[1] = bufR;

  final voiceOut = File(voicePath).openSync(mode: FileMode.write);
  final musicOut = File(musicPath).openSync(mode: FileMode.write);
  final voiceIdx = model.isSpleeter || model.uvrVocalsFirst ? 0 : 1;

  // The voice's level per step, the music's energy.
  final step = (stemStepSec * separationRate).round();
  final levels = Float32List((outFrames / step).ceil() + 1);
  var stepAcc = 0.0;
  var stepFill = 0;
  var stepIdx = 0;
  var musicEnergy = 0.0;

  // The end of the previous chunk inside the crossfade (already faded
  // out), per part: interleaved stereo, [2 * _blend] frames.
  Float32List? tailVoice, tailMusic;
  var written = 0; // frames written to both files
  var cancelled = false;

  final voiceBlock = Int16List(65536 * 2), musicBlock = Int16List(65536 * 2);
  final rnd = Random(3);

  try {
    for (var c = 0; c < chunks; c++) {
      if (cancelMark != null && File(cancelMark).existsSync()) {
        cancelled = true;
        break;
      }
      final startSec = c * core - context;
      final endSec = min((c + 1) * core, seconds) + context;
      final n = (endSec - startSec) * rate;
      final first = startSec * rate;
      final d = pcm.data;
      final inL = bufL.asTypedList(n), inR = bufR.asTypedList(n);
      for (var i = 0; i < n; i++) {
        final f = first + i;
        if (f < 0 || f >= inFrames) {
          inL[i] = 0;
          inR[i] = 0;
        } else {
          inL[i] = d[f * 2] / 32768;
          inR[i] = d[f * 2 + 1] / 32768;
        }
      }
      final out = api.process(engine, chans, 2, n, rate);
      if (out == nullptr) throw Exception('la separación falló');
      try {
        final o = out.ref;
        if (o.numStems < 2) throw Exception('el modelo no dio voz y música');
        final sv = o.stems[voiceIdx], sm = o.stems[1 - voiceIdx];
        final got = min(sv.n, sm.n);
        // Views of the library's arrays (no copy).
        Float32List ch(_Stem s, int i) =>
            s.samples[min(i, s.numChannels - 1)].asTypedList(got);
        final vl = ch(sv, 0), vr = ch(sv, 1);
        final ml = ch(sm, 0), mr = ch(sm, 1);
        // Output frame of this chunk's first sample.
        final base = startSec * separationRate;
        final coreStart = c * core * separationRate;
        final coreEnd = c == chunks - 1
            ? outFrames
            : (c + 1) * core * separationRate;
        double vAt(Float32List p, int f) {
          final k = f - base;
          return k >= 0 && k < got ? p[k] : 0.0;
        }

        // From the start of the fade in (where the previous chunk's tail
        // begins) to the start of this chunk's own tail.
        final from = c == 0 ? 0 : coreStart - _blend;
        final to = c == chunks - 1 ? outFrames : coreEnd - _blend;
        var bi = 0;
        void flush() {
          if (bi == 0) return;
          voiceOut.writeFromSync(voiceBlock.buffer.asUint8List(0, bi * 4));
          musicOut.writeFromSync(musicBlock.buffer.asUint8List(0, bi * 4));
          bi = 0;
        }

        for (var f = from; f < to; f++) {
          var l1 = vAt(vl, f), r1 = vAt(vr, f);
          var l2 = vAt(ml, f), r2 = vAt(mr, f);
          final inFade = c > 0 && f < coreStart + _blend;
          if (inFade) {
            final k = f - (coreStart - _blend);
            final w = (k + 0.5) / (2 * _blend);
            l1 = l1 * w + tailVoice![k * 2];
            r1 = r1 * w + tailVoice[k * 2 + 1];
            l2 = l2 * w + tailMusic![k * 2];
            r2 = r2 * w + tailMusic[k * 2 + 1];
          }
          // Statistics.
          final mono = (l1 + r1) * 0.5;
          stepAcc += mono * mono;
          if (++stepFill == step) {
            levels[stepIdx++] = sqrt(stepAcc / step);
            stepAcc = 0;
            stepFill = 0;
          }
          musicEnergy += (l2 * l2 + r2 * r2) * 0.5;
          // 16 bits, with a whisper of dither.
          final dv = (rnd.nextDouble() - rnd.nextDouble()) / 32768;
          voiceBlock[bi * 2] = _s16(l1 + dv);
          voiceBlock[bi * 2 + 1] = _s16(r1 + dv);
          musicBlock[bi * 2] = _s16(l2 + dv);
          musicBlock[bi * 2 + 1] = _s16(r2 + dv);
          if (++bi == 65536) flush();
        }
        flush();
        written = to;
        if (c < chunks - 1) {
          // This chunk's end, faded out, for the next one.
          tailVoice = Float32List(4 * _blend);
          tailMusic = Float32List(4 * _blend);
          for (var k = 0; k < 2 * _blend; k++) {
            final f = coreEnd - _blend + k;
            final w = 1 - (k + 0.5) / (2 * _blend);
            tailVoice[k * 2] = vAt(vl, f) * w;
            tailVoice[k * 2 + 1] = vAt(vr, f) * w;
            tailMusic[k * 2] = vAt(ml, f) * w;
            tailMusic[k * 2 + 1] = vAt(mr, f) * w;
          }
        }
      } finally {
        api.destroyOutput(out);
      }
      onProgress?.call((c + 1) / chunks);
    }
  } finally {
    api.destroy(engine);
    calloc.free(bufL);
    calloc.free(bufR);
    calloc.free(chans);
    voiceOut.closeSync();
    musicOut.closeSync();
    _giveMemoryBack();
  }
  if (cancelled) {
    for (final p in [voicePath, musicPath]) {
      try {
        File(p).deleteSync();
      } catch (_) {}
    }
    return null;
  }
  if (stepFill > 0 && stepIdx < levels.length) {
    levels[stepIdx++] = sqrt(stepAcc / stepFill);
  }
  final used = Float32List.fromList(levels.sublist(0, stepIdx));
  return StemStats(
    frames: written,
    voiceLevel: used,
    voiceDb: _singingDb(used),
    musicDb: 10 * log(musicEnergy / max(1, written) + 1e-12) / ln10,
  );
}

int _s16(double v) => (v.clamp(-1.0, 1.0) * 32767).round();

/// The voice's level where it sings: the 90th percentile of its steps.
double _singingDb(Float32List levels) {
  if (levels.isEmpty) return -90;
  final sorted = Float32List.fromList(levels)..sort();
  final v = sorted[(sorted.length * 0.9).floor().clamp(0, sorted.length - 1)];
  return 20 * log(v + 1e-9) / ln10;
}

/// onnxruntime frees hundreds of MB when the engine goes, but the C
/// allocator keeps them for later unless asked: give them back to the
/// system (Linux: malloc_trim; Android: M_PURGE; Apple: pressure relief).
/// Windows returns big blocks by itself.
void _giveMemoryBack() {
  try {
    if (Platform.isLinux) {
      DynamicLibrary.process()
          .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'malloc_trim',
          )(0);
    } else if (Platform.isAndroid) {
      const mPurge = -101;
      DynamicLibrary.open('libc.so')
          .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
            'mallopt',
          )(mPurge, 0);
    } else if (Platform.isMacOS || Platform.isIOS) {
      DynamicLibrary.process().lookupFunction<
        IntPtr Function(Pointer<Void>, IntPtr),
        int Function(Pointer<Void>, int)
      >('malloc_zone_pressure_relief')(nullptr, 0);
    }
  } catch (_) {}
}
