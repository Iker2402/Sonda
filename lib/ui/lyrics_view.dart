import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/whisper_service.dart';
import '../utils/lrc.dart';
import 'karaoke_screen.dart';
import 'lyrics_editor.dart';
import 'widgets/lrclib_button.dart';

class LyricsView extends StatefulWidget {
  const LyricsView({super.key, required this.song});
  final Song song;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  Lyrics? _lyrics;
  bool _loading = true;
  String? _loadedFor;
  int _current = -1;
  List<GlobalKey> _keys = [];
  StreamSubscription<Duration>? _posSub;
  bool _userScrolling = false;
  Timer? _resumeAutoScroll;

  @override
  void initState() {
    super.initState();
    _load();
    _posSub = player.positionTicker.listen(_onPosition);
  }

  @override
  void didUpdateWidget(LyricsView old) {
    super.didUpdateWidget(old);
    if (_loadedFor != '${widget.song.id}|${widget.song.lyricsFile}') _load();
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _resumeAutoScroll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final song = widget.song;
    final key = '${song.id}|${song.lyricsFile}';
    _loadedFor = key;
    setState(() => _loading = true);
    final text = await library.readLyrics(song);
    if (!mounted || _loadedFor != key) return;
    final lyrics = text == null ? null : Lyrics.parse(text);
    setState(() {
      _lyrics = (lyrics == null || lyrics.isEmpty) ? null : lyrics;
      _keys = List.generate(_lyrics?.lines.length ?? 0, (_) => GlobalKey());
      _current = -1;
      _loading = false;
    });
  }

  void _onPosition(Duration pos) {
    final l = _lyrics;
    if (l == null || !l.synced || !mounted) return;
    // Small lead so the line lights up as it is sung, not after.
    final idx = l.indexAt(pos + const Duration(milliseconds: 250));
    if (idx == _current) return;
    setState(() => _current = idx);
    if (idx >= 0 && !_userScrolling) {
      final ctx = _keys[idx].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.4,
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    final l = _lyrics;
    if (l == null) return _empty(context);

    final lines = l.lines;
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n is UserScrollNotification) {
          _userScrolling = true;
          _resumeAutoScroll?.cancel();
          _resumeAutoScroll = Timer(
            const Duration(seconds: 3),
            () => _userScrolling = false,
          );
        }
        return false;
      },
      child: ShaderMask(
        shaderCallback: (r) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.black,
            Colors.black,
            Colors.transparent,
          ],
          stops: [0, 0.08, 0.92, 1],
        ).createShader(r),
        blendMode: BlendMode.dstIn,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 80),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < lines.length; i++)
                GestureDetector(
                  key: _keys[i],
                  behavior: HitTestBehavior.opaque,
                  onTap: l.synced ? () => player.seek(lines[i].time) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 250),
                      style:
                          (theme.textTheme.headlineSmall ?? const TextStyle())
                              .copyWith(
                                fontSize: l.synced ? 25 : 20,
                                height: 1.25,
                                fontWeight: l.synced
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: !l.synced
                                    ? theme.colorScheme.onSurface
                                    : i == _current
                                    ? theme.colorScheme.onSurface
                                    : theme.colorScheme.onSurface.withValues(
                                        alpha: i < _current ? 0.35 : 0.5,
                                      ),
                              ),
                      child: Text(lines[i].text.isEmpty ? '♪' : lines[i].text),
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: () => openKaraoke(context),
                    icon: const Icon(Icons.mic_rounded),
                    label: const Text('Karaoke'),
                  ),
                  TextButton.icon(
                    onPressed: () => _openEditor(context),
                    icon: const Icon(Icons.edit_note_rounded),
                    label: Text(
                      l.synced ? 'Editar letra' : 'Editar o sincronizar letra',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openEditor(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => LyricsEditor(song: widget.song)),
  );

  Widget _empty(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lyrics_outlined,
              size: 56,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              'Esta canción no tiene letra',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              'Búscala en internet (se guarda y luego funciona sin conexión), '
              'importa un archivo .lrc (sincronizado) o .txt, o pégala tú.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                LrcLibButton(song: widget.song, onFound: _load),
                FilledButton.tonalIcon(
                  onPressed: () => library.pickLyrics(widget.song),
                  icon: const Icon(Icons.file_open_rounded),
                  label: const Text('Importar .lrc / .txt'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _openEditor(context),
                  icon: const Icon(Icons.edit_rounded),
                  label: const Text('Escribir o pegar'),
                ),
              ],
            ),
            if (WhisperService.supported) ...[
              const SizedBox(height: 18),
              _WhisperButton(song: widget.song),
            ],
          ],
        ),
      ),
    );
  }
}

/// PC: transcribe the song with Whisper, with the model download on the way.
class _WhisperButton extends StatelessWidget {
  const _WhisperButton({required this.song});
  final Song song;

  Future<void> _start(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    if (whisper.binaryPath == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Esta versión de Sonda no incluye Whisper.'),
        ),
      );
      return;
    }
    final model = whisper.model;
    if (!whisper.modelInstalled(model)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Descargar el modelo de Whisper'),
          content: Text(
            'La primera vez hay que descargar el modelo «${model.id}» (${model.sizeMb} MB). '
            'Después las letras se generan en tu PC, sin internet. Puedes cambiar de modelo en Ajustes.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Descargar'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      await whisper.downloadModel(model);
      if (!whisper.modelInstalled(model)) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(whisper.downloadError ?? 'Descarga cancelada'),
          ),
        );
        return;
      }
    }
    try {
      await whisper.transcribe(song);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: whisper,
      builder: (context, _) {
        if (whisper.downloadingId != null) {
          return _progress(
            theme,
            'Descargando el modelo «${whisper.downloadingId}»',
            whisper.downloadProgress,
            whisper.cancelDownload,
          );
        }
        if (whisper.currentSongId == song.id) {
          return _progress(
            theme,
            whisper.stage,
            whisper.transcribeProgress,
            whisper.cancel,
          );
        }
        final pos = whisper.queue.indexOf(song.id);
        if (pos >= 0) {
          return Text(
            'En cola para transcribir (${pos + 1} delante)',
            style: theme.textTheme.bodyMedium,
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton.icon(
              onPressed: () => _start(context),
              icon: const Icon(Icons.auto_awesome_rounded),
              label: const Text('Letra automática (Whisper)'),
            ),
            const SizedBox(height: 6),
            Text(
              'Escucha la canción en tu PC y escribe la letra sincronizada. Tarda unos minutos.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _progress(
    ThemeData theme,
    String label,
    double? value,
    VoidCallback onCancel,
  ) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value == null ? '$label…' : '$label… ${(value * 100).round()} %',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: value),
          TextButton(onPressed: onCancel, child: const Text('Cancelar')),
        ],
      ),
    );
  }
}
