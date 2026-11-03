import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Where libsonda_dsp is (tests); null: with the app.
String? dspLibPath = Platform.environment['SONDA_DSP_LIB']?.isNotEmpty == true
    ? Platform.environment['SONDA_DSP_LIB']
    : null;

typedef _StretchC = Int32 Function(
  Pointer<Float>,
  Int32,
  Int32,
  Pointer<Float>,
  Int32,
  Float,
  Int32,
  Int32,
);
typedef _StretchD = int Function(
  Pointer<Float>,
  int,
  int,
  Pointer<Float>,
  int,
  double,
  int,
  int,
);

_StretchD? _stretch;

_StretchD _open() {
  if (_stretch != null) return _stretch!;
  final DynamicLibrary lib;
  if (dspLibPath != null) {
    lib = DynamicLibrary.open(File(dspLibPath!).absolute.path);
  } else if (Platform.isWindows) {
    final dir = File(Platform.resolvedExecutable).parent.path;
    lib = DynamicLibrary.open('$dir${Platform.pathSeparator}sonda_dsp.dll');
  } else if (Platform.isMacOS || Platform.isIOS) {
    lib = DynamicLibrary.process();
  } else if (Platform.isLinux) {
    // Next to the app's other libraries (the bundle's lib folder).
    final dir = File(Platform.resolvedExecutable).parent.path;
    final bundled = File('$dir/lib/libsonda_dsp.so');
    lib = DynamicLibrary.open(
      bundled.existsSync() ? bundled.path : 'libsonda_dsp.so',
    );
  } else {
    lib = DynamicLibrary.open('libsonda_dsp.so');
  }
  return _stretch = lib.lookupFunction<_StretchC, _StretchD>('sonda_stretch');
}

/// Whether the native helpers are in this build.
bool stretchAvailable() {
  try {
    _open();
    return true;
  } catch (_) {
    return false;
  }
}

/// Stretches [channels] (each the same length) to [outFrames] frames and
/// transposes them by [semitones], keeping the downbeats in place (the
/// first input sample lands on the first output sample). [formants]: keep a
/// voice's timbre when transposing. Signalsmith Stretch (native).
List<Float32List> stretchChannels(
  List<Float32List> channels,
  int outFrames, {
  double semitones = 0,
  bool formants = false,
  int sampleRate = 44100,
}) {
  final f = _open();
  final c = channels.length;
  final inFrames = channels.first.length;
  final inp = malloc<Float>(c * inFrames);
  final out = malloc<Float>(c * outFrames);
  try {
    for (var k = 0; k < c; k++) {
      (inp + k * inFrames).asTypedList(inFrames).setAll(0, channels[k]);
    }
    final ok = f(
      inp,
      c,
      inFrames,
      out,
      outFrames,
      semitones,
      formants ? 1 : 0,
      sampleRate,
    );
    return [
      for (var k = 0; k < c; k++)
        ok == 1
            ? Float32List.fromList((out + k * outFrames).asTypedList(outFrames))
            : Float32List(outFrames),
    ];
  } finally {
    malloc.free(inp);
    malloc.free(out);
  }
}
