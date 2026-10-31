import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../utils/lrc.dart';

/// Write/paste lyrics, and turn plain lyrics into synced (.lrc) lyrics by
/// tapping along with the song.
class LyricsEditor extends StatefulWidget {
  const LyricsEditor({super.key, required this.song});
  final Song song;

  @override
  State<LyricsEditor> createState() => _LyricsEditorState();
}

class _LyricsEditorState extends State<LyricsEditor> {
  final _text = TextEditingController();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    library.readLyrics(widget.song).then((t) {
      if (!mounted) return;
      setState(() {
        _text.text = t ?? '';
        _loading = false;
      });
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await library.saveLyrics(widget.song, _text.text);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _sync() async {
    final plain = Lyrics.parse(_text.text).lines
        .map((l) => l.text)
        .where((t) => t.isNotEmpty)
        .toList();
    if (plain.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Escribe o pega primero la letra')),
      );
      return;
    }
    final lrc = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => _SyncPage(song: widget.song, lines: plain),
      ),
    );
    if (lrc != null) setState(() => _text.text = lrc);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Letra'),
        actions: [
          TextButton(
            onPressed: _loading ? null : _save,
            child: const Text('Guardar'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                children: [
                  Text(
                    'Pega la letra en texto normal o en formato LRC ([01:23.45] línea). '
                    'Con "Sincronizar" la canción suena y tú tocas al empezar cada línea.',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: TextField(
                      controller: _text,
                      expands: true,
                      maxLines: null,
                      textAlignVertical: TextAlignVertical.top,
                      decoration: const InputDecoration(
                        hintText: 'Letra de la canción…',
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => library.pickLyrics(widget.song).then(
                            (ok) async {
                              if (!ok) return;
                              final t = await library.readLyrics(widget.song);
                              if (mounted) setState(() => _text.text = t ?? '');
                            },
                          ),
                          icon: const Icon(Icons.file_open_rounded),
                          label: const Text('Importar archivo'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: _sync,
                          icon: const Icon(Icons.timer_outlined),
                          label: const Text('Sincronizar'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
    );
  }
}

class _SyncPage extends StatefulWidget {
  const _SyncPage({required this.song, required this.lines});
  final Song song;
  final List<String> lines;

  @override
  State<_SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<_SyncPage> {
  final List<Duration> _stamps = [];
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // Start the song from the beginning.
    final current = player.currentSong.value;
    if (current?.id == widget.song.id) {
      player.seek(Duration.zero);
      player.play();
    } else {
      player.playSongs([widget.song]);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _mark() {
    if (_stamps.length >= widget.lines.length) return;
    setState(() => _stamps.add(player.position));
    if (_scroll.hasClients) {
      _scroll.animateTo(
        (_stamps.length * 52.0 - 120).clamp(
          0,
          _scroll.position.maxScrollExtent,
        ),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
    if (_stamps.length == widget.lines.length) _finish();
  }

  void _undo() {
    if (_stamps.isEmpty) return;
    setState(() => _stamps.removeLast());
    final back = _stamps.isEmpty ? Duration.zero : _stamps.last;
    player.seek(back);
  }

  void _finish() {
    String fmt(Duration d) {
      final m = d.inMinutes.toString().padLeft(2, '0');
      final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
      final cs = (d.inMilliseconds.remainder(1000) ~/ 10).toString().padLeft(
        2,
        '0',
      );
      return '[$m:$s.$cs]';
    }

    final b = StringBuffer()
      ..writeln('[ti:${widget.song.title}]')
      ..writeln('[ar:${widget.song.artist}]');
    for (var i = 0; i < _stamps.length; i++) {
      b.writeln('${fmt(_stamps[i])}${widget.lines[i]}');
    }
    // Lines that were not reached keep the last timestamp + 2s each.
    for (var i = _stamps.length; i < widget.lines.length; i++) {
      final t =
          (_stamps.isEmpty ? Duration.zero : _stamps.last) +
          Duration(seconds: 2 * (i - _stamps.length + 1));
      b.writeln('${fmt(t)}${widget.lines[i]}');
    }
    Navigator.pop(context, b.toString());
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final next = _stamps.length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sincronizar letra'),
        actions: [
          TextButton(onPressed: _finish, child: const Text('Terminar')),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              itemCount: widget.lines.length,
              itemExtent: 52,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemBuilder: (context, i) => Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.lines[i],
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: i == next ? 20 : 16,
                    fontWeight: i == next ? FontWeight.w800 : FontWeight.w500,
                    color: i < next
                        ? scheme.primary
                        : i == next
                        ? scheme.onSurface
                        : scheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  IconButton.outlined(
                    tooltip: 'Deshacer',
                    onPressed: _undo,
                    icon: const Icon(Icons.undo_rounded),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 64,
                      child: FilledButton(
                        onPressed: _mark,
                        child: Text(
                          next < widget.lines.length
                              ? 'Toca cuando empiece la línea'
                              : 'Listo',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
