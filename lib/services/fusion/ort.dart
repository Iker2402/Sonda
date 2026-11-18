import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'separation.dart' show openSherpa, sherpaLibPath;

/// The few calls of onnxruntime's C API that running a model needs. The
/// library is the one sherpa-onnx already brings (Android, Windows, Linux):
/// loading sherpa loads it, so both share one copy.
///
/// The C API is a table of function pointers whose order never changes
/// between versions (new ones are only added at the end); the indices
/// below are positions in `struct OrtApi` (onnxruntime_c_api.h).
class Ort {
  Ort._(this._api, {this.appendDml});

  final Pointer<Pointer<Void>> _api;

  /// Puts the graphics card (DirectML) in a session's options; only in the
  /// onnxruntime that has it.
  final Pointer<Void> Function(Pointer<Void> options, int device)? appendDml;

  static Ort? _instance, _gpu;

  /// Windows: onnxruntime with DirectML, which runs the model on any
  /// graphics card of the last ten years (NVIDIA, AMD or Intel). It goes
  /// next to the exe with another name (onnxruntime_dml.dll, plus
  /// DirectML.dll): it is an older version than the one sherpa-onnx needs,
  /// so the two are kept apart and only the separation by Demucs uses it.
  static String? get gpuLibPath {
    // Tests point at it (SONDA_ORT_DML), as they do with sherpa.
    final given = Platform.environment['SONDA_ORT_DML'];
    if (given != null && given.isNotEmpty) return given;
    if (!Platform.isWindows) return null;
    final dir = File(Platform.resolvedExecutable).parent.path;
    final path = '$dir${Platform.pathSeparator}onnxruntime_dml.dll';
    return File(path).existsSync() ? path : null;
  }

  /// The graphics-card onnxruntime (once per isolate). Throws if it is not
  /// there or does not load.
  static Ort openGpu() {
    if (_gpu != null) return _gpu!;
    final path = gpuLibPath;
    if (path == null) throw StateError('No hay onnxruntime con DirectML');
    // Our DirectML.dll first: once loaded, onnxruntime takes it and not
    // the older one Windows has in System32.
    final dml = File(
      '${File(path).parent.path}${Platform.pathSeparator}DirectML.dll',
    );
    if (dml.existsSync()) DynamicLibrary.open(dml.path);
    final lib = DynamicLibrary.open(path);
    final append = lib
        .lookupFunction<
          Pointer<Void> Function(Pointer<Void>, Int32),
          Pointer<Void> Function(Pointer<Void>, int)
        >('OrtSessionOptionsAppendExecutionProvider_DML');
    return _gpu = Ort._(_apiOf(lib), appendDml: append);
  }

  static Pointer<Pointer<Void>> _apiOf(DynamicLibrary lib) {
    final base = lib
        .lookupFunction<
          Pointer<Pointer<Void>> Function(),
          Pointer<Pointer<Void>> Function()
        >('OrtGetApiBase')();
    final getApi = base[0]
        .cast<NativeFunction<Pointer<Pointer<Void>> Function(Uint32)>>()
        .asFunction<Pointer<Pointer<Void>> Function(int)>();
    // Version 17 of the table has everything used here (onnxruntime 1.17+).
    final api = getApi(17);
    if (api == nullptr) throw StateError('onnxruntime demasiado antiguo');
    return api;
  }

  /// Opens onnxruntime (once per isolate). Throws if it is not there.
  static Ort open() {
    if (_instance != null) return _instance!;
    // sherpa first: on Windows it takes care of using our onnxruntime.dll
    // and not an older one in System32.
    openSherpa();
    final DynamicLibrary lib;
    if (Platform.isWindows) {
      final dir = sherpaLibPath != null
          ? File(sherpaLibPath!).absolute.parent.path
          : File(Platform.resolvedExecutable).parent.path;
      lib = DynamicLibrary.open('$dir${Platform.pathSeparator}onnxruntime.dll');
    } else if (sherpaLibPath != null) {
      final dir = File(sherpaLibPath!).absolute.parent.path;
      lib = DynamicLibrary.open('$dir/libonnxruntime.so');
    } else if (Platform.isMacOS || Platform.isIOS) {
      lib = DynamicLibrary.process();
    } else {
      // Linux: in the bundle's lib folder, next to sherpa's.
      final dir = File(Platform.resolvedExecutable).parent.path;
      final bundled = File('$dir/lib/libonnxruntime.so');
      lib = DynamicLibrary.open(
        Platform.isLinux && bundled.existsSync()
            ? bundled.path
            : 'libonnxruntime.so',
      );
    }
    return _instance = Ort._(_apiOf(lib));
  }

  late final _getErrorMessage = _api[2]
      .cast<NativeFunction<Pointer<Utf8> Function(Pointer<Void>)>>()
      .asFunction<Pointer<Utf8> Function(Pointer<Void>)>();
  late final _releaseStatus = _api[93]
      .cast<NativeFunction<Void Function(Pointer<Void>)>>()
      .asFunction<void Function(Pointer<Void>)>();

  void check(Pointer<Void> status) {
    if (status == nullptr) return;
    final msg = _getErrorMessage(status).toDartString();
    _releaseStatus(status);
    throw OrtException(msg);
  }

  late final createEnv = _api[3]
      .cast<
        NativeFunction<
          Pointer<Void> Function(Int32, Pointer<Utf8>, Pointer<Pointer<Void>>)
        >
      >()
      .asFunction<
        Pointer<Void> Function(int, Pointer<Utf8>, Pointer<Pointer<Void>>)
      >();
  late final createSession = _api[7]
      .cast<
        NativeFunction<
          Pointer<Void> Function(
            Pointer<Void>,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<Pointer<Void>>,
          )
        >
      >()
      .asFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Pointer<Void>>,
        )
      >();
  late final run = _api[9]
      .cast<
        NativeFunction<
          Pointer<Void> Function(
            Pointer<Void>,
            Pointer<Void>,
            Pointer<Pointer<Utf8>>,
            Pointer<Pointer<Void>>,
            Size,
            Pointer<Pointer<Utf8>>,
            Size,
            Pointer<Pointer<Void>>,
          )
        >
      >()
      .asFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Pointer<Utf8>>,
          Pointer<Pointer<Void>>,
          int,
          Pointer<Pointer<Utf8>>,
          int,
          Pointer<Pointer<Void>>,
        )
      >();
  late final createSessionOptions = _api[10]
      .cast<NativeFunction<Pointer<Void> Function(Pointer<Pointer<Void>>)>>()
      .asFunction<Pointer<Void> Function(Pointer<Pointer<Void>>)>();
  late final setSessionExecutionMode = _api[13]
      .cast<NativeFunction<Pointer<Void> Function(Pointer<Void>, Int32)>>()
      .asFunction<Pointer<Void> Function(Pointer<Void>, int)>();
  late final disableMemPattern = _api[17]
      .cast<NativeFunction<Pointer<Void> Function(Pointer<Void>)>>()
      .asFunction<Pointer<Void> Function(Pointer<Void>)>();
  late final disableCpuMemArena = _api[19]
      .cast<NativeFunction<Pointer<Void> Function(Pointer<Void>)>>()
      .asFunction<Pointer<Void> Function(Pointer<Void>)>();
  late final setGraphOptimizationLevel = _api[23]
      .cast<NativeFunction<Pointer<Void> Function(Pointer<Void>, Int32)>>()
      .asFunction<Pointer<Void> Function(Pointer<Void>, int)>();
  late final setIntraOpNumThreads = _api[24]
      .cast<NativeFunction<Pointer<Void> Function(Pointer<Void>, Int32)>>()
      .asFunction<Pointer<Void> Function(Pointer<Void>, int)>();
  late final sessionGetInputCount = _api[30]
      .cast<
        NativeFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Size>)>
      >()
      .asFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Size>)>();
  late final sessionGetOutputCount = _api[31]
      .cast<
        NativeFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Size>)>
      >()
      .asFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Size>)>();
  late final sessionGetInputName = _api[36]
      .cast<
        NativeFunction<
          Pointer<Void> Function(
            Pointer<Void>,
            Size,
            Pointer<Void>,
            Pointer<Pointer<Utf8>>,
          )
        >
      >()
      .asFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          int,
          Pointer<Void>,
          Pointer<Pointer<Utf8>>,
        )
      >();
  late final sessionGetOutputName = _api[37]
      .cast<
        NativeFunction<
          Pointer<Void> Function(
            Pointer<Void>,
            Size,
            Pointer<Void>,
            Pointer<Pointer<Utf8>>,
          )
        >
      >()
      .asFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          int,
          Pointer<Void>,
          Pointer<Pointer<Utf8>>,
        )
      >();
  late final createTensorWithData = _api[49]
      .cast<
        NativeFunction<
          Pointer<Void> Function(
            Pointer<Void>,
            Pointer<Void>,
            Size,
            Pointer<Int64>,
            Size,
            Int32,
            Pointer<Pointer<Void>>,
          )
        >
      >()
      .asFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<Int64>,
          int,
          int,
          Pointer<Pointer<Void>>,
        )
      >();
  late final getTensorMutableData = _api[51]
      .cast<
        NativeFunction<
          Pointer<Void> Function(Pointer<Void>, Pointer<Pointer<Void>>)
        >
      >()
      .asFunction<
        Pointer<Void> Function(Pointer<Void>, Pointer<Pointer<Void>>)
      >();
  late final createCpuMemoryInfo = _api[69]
      .cast<
        NativeFunction<
          Pointer<Void> Function(Int32, Int32, Pointer<Pointer<Void>>)
        >
      >()
      .asFunction<Pointer<Void> Function(int, int, Pointer<Pointer<Void>>)>();
  late final getAllocatorWithDefaultOptions = _api[78]
      .cast<NativeFunction<Pointer<Void> Function(Pointer<Pointer<Void>>)>>()
      .asFunction<Pointer<Void> Function(Pointer<Pointer<Void>>)>();
  late final allocatorFree = _api[76]
      .cast<
        NativeFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Void>)>
      >()
      .asFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Void>)>();
  late final releaseEnv = _api[92]
      .cast<NativeFunction<Void Function(Pointer<Void>)>>()
      .asFunction<void Function(Pointer<Void>)>();
  late final releaseMemoryInfo = _api[94]
      .cast<NativeFunction<Void Function(Pointer<Void>)>>()
      .asFunction<void Function(Pointer<Void>)>();
  late final releaseSession = _api[95]
      .cast<NativeFunction<Void Function(Pointer<Void>)>>()
      .asFunction<void Function(Pointer<Void>)>();
  late final releaseValue = _api[96]
      .cast<NativeFunction<Void Function(Pointer<Void>)>>()
      .asFunction<void Function(Pointer<Void>)>();
  late final releaseSessionOptions = _api[100]
      .cast<NativeFunction<Void Function(Pointer<Void>)>>()
      .asFunction<void Function(Pointer<Void>)>();
}

class OrtException implements Exception {
  OrtException(this.message);
  final String message;
  @override
  String toString() => 'onnxruntime: $message';
}

/// A loaded model with float32 inputs and outputs.
class OrtModel {
  OrtModel._(
    this._ort,
    this._env,
    this._session,
    this._mem,
    this.inputs,
    this.outputs,
  );

  final Ort _ort;
  final Pointer<Void> _env, _session, _mem;
  final List<String> inputs, outputs;

  /// With [gpu], on the graphics card (Windows; throws if it cannot).
  static OrtModel load(
    String path, {
    int threads = 4,
    bool arena = false,
    bool gpu = false,
  }) {
    final ort = gpu ? Ort.openGpu() : Ort.open();
    return using((arenaAlloc) {
      final out = arenaAlloc<Pointer<Void>>();
      ort.check(
        ort.createEnv(
          3 /* ORT_LOGGING_LEVEL_ERROR */,
          'sonda'.toNativeUtf8(allocator: arenaAlloc),
          out,
        ),
      );
      final env = out.value;
      ort.check(ort.createSessionOptions(out));
      final opts = out.value;
      try {
        ort.check(ort.setIntraOpNumThreads(opts, threads));
        // Basic graph fusions and no memory pattern: a third less memory at
        // its peak (2.4 GB instead of 3.7 GB for Demucs), and faster.
        ort.check(
          ort.setGraphOptimizationLevel(opts, 1 /* ORT_ENABLE_BASIC */),
        );
        if (!arena) {
          ort.check(ort.disableCpuMemArena(opts));
          ort.check(ort.disableMemPattern(opts));
        }
        final dml = ort.appendDml;
        if (gpu && dml != null) {
          // What DirectML asks for: one step at a time, no memory pattern.
          ort.check(ort.setSessionExecutionMode(opts, 0 /* SEQUENTIAL */));
          ort.check(ort.disableMemPattern(opts));
          ort.check(dml(opts, 0));
        }
        final Pointer<Void> p = Platform.isWindows
            ? path.toNativeUtf16(allocator: arenaAlloc).cast()
            : path.toNativeUtf8(allocator: arenaAlloc).cast();
        ort.check(ort.createSession(env, p, opts, out));
      } finally {
        ort.releaseSessionOptions(opts);
      }
      final session = out.value;
      ort.check(
        ort.createCpuMemoryInfo(
          0 /* OrtDeviceAllocator */,
          0 /* OrtMemTypeDefault */,
          out,
        ),
      );
      final mem = out.value;
      ort.check(ort.getAllocatorWithDefaultOptions(out));
      final alloc = out.value;
      final n = arenaAlloc<Size>();
      final name = arenaAlloc<Pointer<Utf8>>();
      List<String> names(bool input) {
        ort.check(
          input
              ? ort.sessionGetInputCount(session, n)
              : ort.sessionGetOutputCount(session, n),
        );
        return [
          for (var i = 0; i < n.value; i++)
            () {
              ort.check(
                input
                    ? ort.sessionGetInputName(session, i, alloc, name)
                    : ort.sessionGetOutputName(session, i, alloc, name),
              );
              final s = name.value.toDartString();
              ort.check(ort.allocatorFree(alloc, name.value.cast()));
              return s;
            }(),
        ];
      }

      return OrtModel._(ort, env, session, mem, names(true), names(false));
    });
  }

  /// Runs the model. [feeds]: one (data, shape) per input, in [inputs]
  /// order. Returns the outputs (in [outputs] order) copied into Dart.
  List<Float32List> run(
    List<(Float32List, List<int>)> feeds,
    List<int> outputSizes,
  ) {
    final ort = _ort;
    return using((a) {
      final values = a<Pointer<Void>>(feeds.length);
      final inNames = a<Pointer<Utf8>>(inputs.length);
      final outNames = a<Pointer<Utf8>>(outputs.length);
      final outValues = a<Pointer<Void>>(outputs.length);
      for (var i = 0; i < inputs.length; i++) {
        inNames[i] = inputs[i].toNativeUtf8(allocator: a);
      }
      for (var i = 0; i < outputs.length; i++) {
        outNames[i] = outputs[i].toNativeUtf8(allocator: a);
        outValues[i] = nullptr;
      }
      final created = <Pointer<Void>>[];
      try {
        for (var i = 0; i < feeds.length; i++) {
          final (data, shape) = feeds[i];
          final buf = a<Float>(data.length);
          buf.asTypedList(data.length).setAll(0, data);
          final dims = a<Int64>(shape.length);
          for (var k = 0; k < shape.length; k++) {
            dims[k] = shape[k];
          }
          final v = a<Pointer<Void>>();
          ort.check(
            ort.createTensorWithData(
              _mem,
              buf.cast(),
              data.length * 4,
              dims,
              shape.length,
              1 /* FLOAT */,
              v,
            ),
          );
          values[i] = v.value;
          created.add(v.value);
        }
        ort.check(
          ort.run(
            _session,
            nullptr,
            inNames,
            values,
            feeds.length,
            outNames,
            outputs.length,
            outValues,
          ),
        );
        final p = a<Pointer<Void>>();
        return [
          for (var i = 0; i < outputs.length; i++)
            () {
              ort.check(ort.getTensorMutableData(outValues[i], p));
              return Float32List.fromList(
                p.value.cast<Float>().asTypedList(outputSizes[i]),
              );
            }(),
        ];
      } finally {
        for (final v in created) {
          ort.releaseValue(v);
        }
        for (var i = 0; i < outputs.length; i++) {
          if (outValues[i] != nullptr) ort.releaseValue(outValues[i]);
        }
      }
    });
  }

  void close() {
    _ort.releaseSession(_session);
    _ort.releaseMemoryInfo(_mem);
    _ort.releaseEnv(_env);
  }
}
