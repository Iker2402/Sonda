import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Text tags of an MP4 / M4A file, from moov/udta/meta/ilst: '©nam' (title),
/// '©ART' (artist), 'aART', '©alb', '©day' (date), '©gen', '©cmt'
/// (comment), 'desc' and 'ldes' (description, written by yt-dlp and
/// iTunes). The general tag reader skips the description and the comment.
/// Only box headers and the tag list are read, wherever the moov box is.
Map<String, String> readMp4TextTags(String path) {
  final out = <String, String>{};
  RandomAccessFile? f;
  try {
    f = File(path).openSync();
    final length = f.lengthSync();
    _walk(f, 0, length, const ['moov', 'udta', 'meta', 'ilst'], 0, out);
  } catch (_) {
    // Not an MP4 or damaged: no extra tags.
  } finally {
    f?.closeSync();
  }
  return out;
}

const _maxTagBytes = 1 << 20;

void _walk(
  RandomAccessFile f,
  int start,
  int end,
  List<String> path,
  int depth,
  Map<String, String> out,
) {
  var pos = start;
  while (pos + 8 <= end) {
    f.setPositionSync(pos);
    final head = f.readSync(8);
    if (head.length < 8) return;
    var size = _u32(head, 0);
    final type = latin1.decode(head.sublist(4, 8));
    var headerLen = 8;
    if (size == 1) {
      final big = f.readSync(8);
      if (big.length < 8) return;
      size = (_u32(big, 0) << 32) | _u32(big, 4);
      headerLen = 16;
    } else if (size == 0) {
      size = end - pos;
    }
    if (size < headerLen || pos + size > end) return;
    final bodyStart = pos + headerLen, bodyEnd = pos + size;

    if (depth < path.length && type == path[depth]) {
      var childStart = bodyStart;
      if (type == 'meta') {
        // Usually a "full box" (4 bytes of version and flags), but not in
        // every file: look at what follows.
        f.setPositionSync(bodyStart);
        final peek = f.readSync(8);
        final nextType = peek.length == 8
            ? latin1.decode(peek.sublist(4, 8))
            : '';
        if (nextType != 'hdlr' && nextType != 'ilst') childStart += 4;
      }
      if (type == 'ilst') {
        _readItems(f, childStart, bodyEnd, out);
        return;
      }
      _walk(f, childStart, bodyEnd, path, depth + 1, out);
      if (depth == 0) return; // only one moov
    }
    pos = bodyEnd;
  }
}

void _readItems(
  RandomAccessFile f,
  int start,
  int end,
  Map<String, String> out,
) {
  var pos = start;
  while (pos + 8 <= end) {
    f.setPositionSync(pos);
    final head = f.readSync(8);
    if (head.length < 8) return;
    final size = _u32(head, 0);
    if (size < 8 || pos + size > end) return;
    final key = latin1.decode(head.sublist(4, 8));
    if (_wanted.contains(key) && size - 8 <= _maxTagBytes) {
      final body = f.readSync(size - 8);
      final text = _dataText(body);
      if (text != null && text.trim().isNotEmpty) out[key] = text.trim();
    }
    pos += size;
  }
}

const _wanted = {
  '©nam',
  '©ART',
  'aART',
  '©alb',
  '©day',
  '©gen',
  '©cmt',
  'desc',
  'ldes',
};

/// The text inside an item's 'data' box (type 1 = UTF-8, 2 = UTF-16).
String? _dataText(Uint8List body) {
  if (body.length < 16) return null;
  final size = _u32(body, 0);
  if (latin1.decode(body.sublist(4, 8)) != 'data' || size > body.length) {
    return null;
  }
  final kind = _u32(body, 8) & 0xFFFFFF;
  final payload = body.sublist(16, size);
  try {
    if (kind == 1) return utf8.decode(payload, allowMalformed: true);
    if (kind == 2) {
      final units = <int>[];
      for (var i = 0; i + 1 < payload.length; i += 2) {
        units.add(payload[i] << 8 | payload[i + 1]);
      }
      return String.fromCharCodes(units);
    }
  } catch (_) {}
  return null;
}

int _u32(List<int> b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
