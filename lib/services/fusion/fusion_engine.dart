import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Output sample rate of every fusion.
const fusionRate = 44100;

/// Stereo 16-bit PCM of a song: interleaved L/R samples at [rate].
class StereoPcm {
  StereoPcm(this.data, this.rate);
  final Int16List data;
  final int rate;

  int get frames => data.length ~/ 2;
  double get seconds => frames / rate;

  /// Reads raw interleaved stereo 16-bit PCM or a 16-bit stereo WAV,
  /// straight into one buffer (a song is tens of MB).
  static StereoPcm read(String path, int rate) {
    final f = File(path).openSync();
    try {
      final length = f.lengthSync();
      final head = f.readSync(min(length, 4096));
      var offset = 0;
      var dataSize = length;
      var r = rate;
      if (head.length > 44 &&
          String.fromCharCodes(head.sublist(0, 4)) == 'RIFF') {
        final bd = ByteData.sublistView(head);
        var p = 12;
        offset = 44;
        while (p + 8 <= head.length) {
          final id = String.fromCharCodes(head.sublist(p, p + 4));
          final size = bd.getUint32(p + 4, Endian.little);
          if (id == 'fmt ') {
            r = bd.getUint32(p + 12, Endian.little);
          } else if (id == 'data') {
            offset = p + 8;
            // Writers that stream may leave the size unset.
            if (size > 0 && size != 0xFFFFFFFF) dataSize = offset + size;
            break;
          }
          p += 8 + size + (size & 1);
        }
      }
      final usable = (min(dataSize, length) - offset) & ~3;
      final data = Int16List(max(0, usable) ~/ 2);
      f.setPositionSync(offset);
      final bytes = data.buffer.asUint8List();
      var got = 0;
      while (got < bytes.length) {
        final n = f.readIntoSync(bytes, got);
        if (n <= 0) break;
        got += n;
      }
      return StereoPcm(data, r);
    } finally {
      f.closeSync();
    }
  }
}

/// WAV header for [frames] stereo 16-bit frames at [rate].
Uint8List wavHeader(int frames, {int rate = fusionRate}) {
  final dataBytes = frames * 4;
  final h = ByteData(44);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      h.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  h.setUint32(4, 36 + dataBytes, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 2, Endian.little);
  h.setUint32(24, rate, Endian.little);
  h.setUint32(28, rate * 4, Endian.little);
  h.setUint16(32, 4, Endian.little);
  h.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  h.setUint32(40, dataBytes, Endian.little);
  return h.buffer.asUint8List();
}
