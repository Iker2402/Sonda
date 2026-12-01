// Reads the pixels that are really on the screen, as a person would see
// them, video included (a video is drawn by its engine straight onto the
// window, so Flutter's own screenshots cannot be trusted to show it).
//
//  - Windows: a copy of the screen with GDI.
//  - Linux: ImageMagick's `import` on the X display (only for local runs).
//  - Android: the integration_test screenshot of the Flutter view.
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:integration_test/integration_test.dart';

/// Average colour of a part of the window, 0-255.
class ScreenSample {
  ScreenSample(this.r, this.g, this.b);
  final double r, g, b;

  /// Positive when green, negative when magenta.
  double get greenness => g - (r + b) / 2;

  @override
  String toString() => '(${r.round()},${g.round()},${b.round()})';
}

abstract class ScreenGrab {
  /// Null when this machine cannot read its screen.
  static Future<ScreenGrab?> create(
    IntegrationTestWidgetsFlutterBinding binding,
  ) async {
    try {
      if (Platform.isWindows) return _WindowsGrab.find();
      if (Platform.isLinux) return await _LinuxGrab.find();
      if (Platform.isAndroid) {
        await binding.convertFlutterSurfaceToImage();
        return _AndroidGrab(binding);
      }
    } catch (_) {
      // No way to look at the screen here.
    }
    return null;
  }

  /// Average colour of [rect]: physical pixels from the top-left corner of
  /// the app's drawing area. Null if that part is off the screen.
  Future<ScreenSample?> sample(ui.Rect rect);
}

/// Average of the pixels of a w x h image, every [step] pixels.
ScreenSample _average(
  Uint8List px,
  int w,
  int h, {
  required int rOff,
  required int gOff,
  required int bOff,
  required int bytesPerPixel,
}) {
  final step = max(1, sqrt(w * h / 40000).floor());
  var r = 0.0, g = 0.0, b = 0.0, n = 0;
  for (var y = 0; y < h; y += step) {
    for (var x = 0; x < w; x += step) {
      final i = (y * w + x) * bytesPerPixel;
      r += px[i + rOff];
      g += px[i + gOff];
      b += px[i + bOff];
      n++;
    }
  }
  return ScreenSample(r / n, g / n, b / n);
}

// ------------------------------------------------------------------ Windows

final class _Point extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int y;
}

final class _BitmapInfoHeader extends Struct {
  @Uint32()
  external int biSize;
  @Int32()
  external int biWidth;
  @Int32()
  external int biHeight;
  @Uint16()
  external int biPlanes;
  @Uint16()
  external int biBitCount;
  @Uint32()
  external int biCompression;
  @Uint32()
  external int biSizeImage;
  @Int32()
  external int biXPelsPerMeter;
  @Int32()
  external int biYPelsPerMeter;
  @Uint32()
  external int biClrUsed;
  @Uint32()
  external int biClrImportant;
}

class _WindowsGrab extends ScreenGrab {
  _WindowsGrab(this._hwnd);
  final int _hwnd;

  static final _user32 = DynamicLibrary.open('user32.dll');
  static final _gdi32 = DynamicLibrary.open('gdi32.dll');

  static final _findWindow = _user32
      .lookupFunction<
        IntPtr Function(Pointer<Utf16>, Pointer<Utf16>),
        int Function(Pointer<Utf16>, Pointer<Utf16>)
      >('FindWindowW');
  static final _setForeground = _user32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'SetForegroundWindow',
      );
  static final _clientToScreen = _user32
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<_Point>),
        int Function(int, Pointer<_Point>)
      >('ClientToScreen');
  static final _getSystemMetrics = _user32
      .lookupFunction<Int32 Function(Int32), int Function(int)>(
        'GetSystemMetrics',
      );
  static final _getDC = _user32
      .lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GetDC');
  static final _releaseDC = _user32
      .lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>(
        'ReleaseDC',
      );
  static final _createCompatibleDC = _gdi32
      .lookupFunction<IntPtr Function(IntPtr), int Function(int)>(
        'CreateCompatibleDC',
      );
  static final _createCompatibleBitmap = _gdi32
      .lookupFunction<
        IntPtr Function(IntPtr, Int32, Int32),
        int Function(int, int, int)
      >('CreateCompatibleBitmap');
  static final _selectObject = _gdi32
      .lookupFunction<IntPtr Function(IntPtr, IntPtr), int Function(int, int)>(
        'SelectObject',
      );
  static final _bitBlt = _gdi32
      .lookupFunction<
        Int32 Function(
          IntPtr,
          Int32,
          Int32,
          Int32,
          Int32,
          IntPtr,
          Int32,
          Int32,
          Uint32,
        ),
        int Function(int, int, int, int, int, int, int, int, int)
      >('BitBlt');
  static final _getDIBits = _gdi32
      .lookupFunction<
        Int32 Function(
          IntPtr,
          IntPtr,
          Uint32,
          Uint32,
          Pointer<Void>,
          Pointer<Void>,
          Uint32,
        ),
        int Function(int, int, int, int, Pointer<Void>, Pointer<Void>, int)
      >('GetDIBits');
  static final _deleteObject = _gdi32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'DeleteObject',
      );
  static final _deleteDC = _gdi32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('DeleteDC');

  static _WindowsGrab? find() {
    final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
    try {
      final hwnd = _findWindow(cls, nullptr);
      if (hwnd == 0) return null;
      _setForeground(hwnd);
      return _WindowsGrab(hwnd);
    } finally {
      calloc.free(cls);
    }
  }

  @override
  Future<ScreenSample?> sample(ui.Rect rect) async {
    final origin = calloc<_Point>();
    final header = calloc<Uint8>(64).cast<_BitmapInfoHeader>();
    Pointer<Uint8>? pixels;
    final screen = _getDC(0);
    final mem = _createCompatibleDC(screen);
    var bitmap = 0;
    try {
      _clientToScreen(_hwnd, origin);
      // Only what is on the screen (the CI screen is smaller than the app).
      final x0 = max(0, origin.ref.x + rect.left.round());
      final y0 = max(0, origin.ref.y + rect.top.round());
      final x1 = min(_getSystemMetrics(0), origin.ref.x + rect.right.round());
      final y1 = min(_getSystemMetrics(1), origin.ref.y + rect.bottom.round());
      final w = x1 - x0, h = y1 - y0;
      if (w < 4 || h < 4) return null;
      bitmap = _createCompatibleBitmap(screen, w, h);
      final old = _selectObject(mem, bitmap);
      // SRCCOPY | CAPTUREBLT (layered and DirectX windows too).
      _bitBlt(mem, 0, 0, w, h, screen, x0, y0, 0x00CC0020 | 0x40000000);
      _selectObject(mem, old);
      header.ref
        ..biSize = 40
        ..biWidth = w
        ..biHeight =
            -h // top-down
        ..biPlanes = 1
        ..biBitCount = 32
        ..biCompression = 0; // BI_RGB
      pixels = calloc<Uint8>(w * h * 4);
      final lines = _getDIBits(
        mem,
        bitmap,
        0,
        h,
        pixels.cast(),
        header.cast(),
        0, // DIB_RGB_COLORS
      );
      if (lines != h) return null;
      return _average(
        pixels.asTypedList(w * h * 4),
        w,
        h,
        rOff: 2,
        gOff: 1,
        bOff: 0,
        bytesPerPixel: 4,
      );
    } finally {
      if (bitmap != 0) _deleteObject(bitmap);
      _deleteDC(mem);
      _releaseDC(0, screen);
      if (pixels != null) calloc.free(pixels);
      calloc.free(header);
      calloc.free(origin);
    }
  }
}

// -------------------------------------------------------------------- Linux

class _LinuxGrab extends ScreenGrab {
  _LinuxGrab(this._x, this._y);
  final int _x, _y;

  static Future<_LinuxGrab?> find() async {
    // Where the window is (no window manager under Xvfb: usually 0,0).
    var x = 0, y = 0;
    try {
      final r = await Process.run('xdotool', [
        'search',
        '--onlyvisible',
        '--name',
        '^sonda\$',
        'getwindowgeometry',
        '--shell',
      ]);
      final out = r.stdout.toString();
      x = int.tryParse(RegExp(r'X=(\d+)').firstMatch(out)?[1] ?? '') ?? 0;
      y = int.tryParse(RegExp(r'Y=(\d+)').firstMatch(out)?[1] ?? '') ?? 0;
    } catch (_) {
      // Without xdotool, the top-left corner.
    }
    final grab = _LinuxGrab(x, y);
    return await grab.sample(const ui.Rect.fromLTWH(0, 0, 8, 8)) == null
        ? null
        : grab;
  }

  @override
  Future<ScreenSample?> sample(ui.Rect rect) async {
    final w = rect.width.round(), h = rect.height.round();
    if (w < 4 || h < 4) return null;
    final r = await Process.run('import', [
      '-window',
      'root',
      '-crop',
      '${w}x$h+${_x + rect.left.round()}+${_y + rect.top.round()}',
      '-depth',
      '8',
      'rgb:-',
    ], stdoutEncoding: null);
    final px = r.stdout as List<int>;
    if (r.exitCode != 0 || px.length < w * h * 3) return null;
    return _average(
      Uint8List.fromList(px),
      w,
      h,
      rOff: 0,
      gOff: 1,
      bOff: 2,
      bytesPerPixel: 3,
    );
  }
}

// ------------------------------------------------------------------ Android

class _AndroidGrab extends ScreenGrab {
  _AndroidGrab(this._binding);
  final IntegrationTestWidgetsFlutterBinding _binding;
  int _n = 0;

  @override
  Future<ScreenSample?> sample(ui.Rect rect) async {
    final png = await _binding.takeScreenshot('vista-${_n++}');
    final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
    final image = (await codec.getNextFrame()).image;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;
      final all = data.buffer.asUint8List();
      final x0 = max(0, rect.left.round()), y0 = max(0, rect.top.round());
      final x1 = min(image.width, rect.right.round());
      final y1 = min(image.height, rect.bottom.round());
      final w = x1 - x0, h = y1 - y0;
      if (w < 4 || h < 4) return null;
      final crop = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        final from = ((y0 + y) * image.width + x0) * 4;
        crop.setRange(y * w * 4, (y + 1) * w * 4, all, from);
      }
      return _average(crop, w, h, rOff: 0, gOff: 1, bOff: 2, bytesPerPixel: 4);
    } finally {
      image.dispose();
      codec.dispose();
    }
  }
}
