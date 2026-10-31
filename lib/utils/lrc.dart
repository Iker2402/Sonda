/// Minimal, tolerant LRC parser. Supports multiple timestamps per line,
/// `[offset:+/-ms]`, and falls back to plain text when there are no tags.
class LyricLine {
  const LyricLine(this.time, this.text);
  final Duration time;
  final String text;
}

class Lyrics {
  const Lyrics({required this.lines, required this.synced});
  final List<LyricLine> lines;
  final bool synced;

  bool get isEmpty => lines.isEmpty;

  /// Index of the line that should be highlighted at [position], or -1.
  int indexAt(Duration position) {
    if (!synced || lines.isEmpty) return -1;
    var lo = 0, hi = lines.length - 1, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (lines[mid].time <= position) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  static final _time = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
  static final _offset = RegExp(
    r'^\[offset:\s*([+-]?\d+)\]',
    caseSensitive: false,
  );
  static final _meta = RegExp(r'^\[[a-zA-Z]+:.*\]$');

  static Lyrics parse(String raw) {
    final text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    var offsetMs = 0;
    final synced = <LyricLine>[];
    final plain = <LyricLine>[];
    for (final rawLine in text.split('\n')) {
      final line = rawLine.trim();
      final off = _offset.firstMatch(line);
      if (off != null) {
        offsetMs = int.tryParse(off.group(1)!) ?? 0;
        continue;
      }
      final matches = _time.allMatches(line).toList();
      if (matches.isEmpty) {
        if (_meta.hasMatch(line)) continue;
        plain.add(LyricLine(Duration.zero, line));
        continue;
      }
      final content = line.substring(matches.last.end).trim();
      for (final m in matches) {
        final min = int.parse(m.group(1)!);
        final sec = int.parse(m.group(2)!);
        final fracStr = m.group(3) ?? '0';
        final frac = int.parse(fracStr);
        final ms = switch (fracStr.length) {
          1 => frac * 100,
          2 => frac * 10,
          _ => frac,
        };
        synced.add(
          LyricLine(
            Duration(minutes: min, seconds: sec, milliseconds: ms),
            content,
          ),
        );
      }
    }
    if (synced.isNotEmpty) {
      synced.sort((a, b) => a.time.compareTo(b.time));
      // LRC offset: positive value = lyrics appear earlier.
      final adjusted = synced
          .map(
            (l) => LyricLine(
              Duration(
                milliseconds: (l.time.inMilliseconds - offsetMs).clamp(
                  0,
                  1 << 31,
                ),
              ),
              l.text,
            ),
          )
          .toList();
      return Lyrics(lines: adjusted, synced: true);
    }
    // Trim leading/trailing blank lines for plain text.
    while (plain.isNotEmpty && plain.first.text.isEmpty) {
      plain.removeAt(0);
    }
    while (plain.isNotEmpty && plain.last.text.isEmpty) {
      plain.removeLast();
    }
    return Lyrics(lines: plain, synced: false);
  }
}
