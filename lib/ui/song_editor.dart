import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/audio_quality.dart';
import '../services/library_service.dart';
import '../services/metadata_cleaner.dart';
import '../services/online_tags.dart';
import 'frame_picker.dart';
import 'lyrics_editor.dart';
import 'widgets/lrclib_button.dart';
import 'theme.dart';
import 'widgets/cover_art.dart';

/// Edit a song's cover, info, colors, style and lyrics.
class SongEditor extends StatefulWidget {
  const SongEditor({super.key, required this.song});
  final Song song;

  @override
  State<SongEditor> createState() => _SongEditorState();
}

class _SongEditorState extends State<SongEditor> {
  late final _title = TextEditingController(text: widget.song.title);
  late final _artist = TextEditingController(text: widget.song.artist);
  late final _album = TextEditingController(text: widget.song.album);
  late final _year = TextEditingController(
    text: widget.song.year?.toString() ?? '',
  );
  late final _genre = TextEditingController(text: widget.song.genre ?? '');
  late final _description = TextEditingController(
    text: widget.song.description ?? '',
  );
  bool _busy = false;

  static const _swatches = [
    0xFFE53935,
    0xFFFF7043,
    0xFFFFB300,
    0xFFC0CA33,
    0xFF43A047,
    0xFF00897B,
    0xFF00ACC1,
    0xFF1E88E5,
    0xFF3949AB,
    0xFF7E57C2,
    0xFFD81B60,
    0xFF8D6E63,
  ];

  Song get song => widget.song;

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _album.dispose();
    _year.dispose();
    _genre.dispose();
    _description.dispose();
    super.dispose();
  }

  void _saveText() {
    final t = _title.text.trim();
    final a = _artist.text.trim();
    if (t.isNotEmpty) song.title = t;
    song.artist = a.isEmpty ? LibraryService.unknownArtist : a;
    song.album = _album.text.trim();
    song.year = validYear(int.tryParse(_year.text.trim()));
    final g = _genre.text.trim();
    song.genre = g.isEmpty ? null : g;
    final d = _description.text.trim();
    song.description = d.isEmpty ? null : d;
    library.update(song);
    if (player.currentSong.value?.id == song.id) player.refreshCurrent();
  }

  /// Album, year, genre and cover from MusicBrainz, only where empty.
  Future<void> _completeOnline() async {
    final messenger = ScaffoldMessenger.of(context);
    _saveText(); // what is written in the boxes counts
    setState(() => _busy = true);
    String msg;
    try {
      final changed = await OnlineTags.complete(library, song);
      msg = changed.isNotEmpty
          ? 'Completado: ${changed.join(', ')}'
          : song.artist == LibraryService.unknownArtist
          ? 'Escribe primero el artista: sin él no se puede buscar bien'
          : OnlineTags.needs(song)
          ? 'MusicBrainz no la tiene clara. Revisa el título y el artista.'
          : 'Ya tiene álbum, año, género y portada';
    } on IOException {
      msg = 'No hay conexión a internet';
    } on TimeoutException {
      msg = 'MusicBrainz no responde. Prueba en un rato.';
    }
    if (!mounted) return;
    _album.text = song.album;
    _year.text = song.year?.toString() ?? '';
    _genre.text = song.genre ?? '';
    setState(() => _busy = false);
    if (player.currentSong.value?.id == song.id) player.refreshCurrent();
    messenger.showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _changeCover() async {
    setState(() => _busy = true);
    try {
      await library.pickCover(song);
      if (player.currentSong.value?.id == song.id) player.refreshCurrent();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _coverFromVideo() async {
    setState(() => _busy = true);
    try {
      final ok = await library.coverFromVideo(song);
      if (player.currentSong.value?.id == song.id) player.refreshCurrent();
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No se pudo sacar un fotograma del vídeo'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickFrame() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => FramePickerScreen(song: song)),
    );
    if (changed == true && mounted) setState(() {});
  }

  void _changed() {
    library.update(song);
    if (player.currentSong.value?.id == song.id) player.refreshCurrent();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final scheme = schemeFor(
      seed: Color(song.themeColor),
      style: song.style ?? settings.defaultStyle,
      brightness: brightness,
    );
    return PopScope(
      onPopInvokedWithResult: (_, _) => _saveText(),
      child: AnimatedTheme(
        data: buildTheme(scheme),
        child: Builder(
          builder: (context) {
            final theme = Theme.of(context);
            return Scaffold(
              appBar: AppBar(title: const Text('Editar canción')),
              body: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                children: [
                  Center(
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        GestureDetector(
                          onTap: _busy ? null : _changeCover,
                          child: CoverArt(song: song, size: 220, radius: 24),
                        ),
                        if (_busy) const CircularProgressIndicator(),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _busy ? null : _changeCover,
                        icon: const Icon(Icons.image_rounded),
                        label: const Text('Cambiar portada'),
                      ),
                      if (song.isVideo) ...[
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _pickFrame,
                          icon: const Icon(Icons.movie_filter_rounded),
                          label: const Text('Elegir fotograma'),
                        ),
                        TextButton.icon(
                          onPressed: _busy ? null : _coverFromVideo,
                          icon: const Icon(Icons.auto_awesome_rounded),
                          label: const Text('Automático'),
                        ),
                      ],
                      if (song.coverFile != null)
                        TextButton(
                          onPressed: () {
                            library.removeCover(song);
                            _changed();
                          },
                          child: const Text('Quitar'),
                        ),
                    ],
                  ),
                  Center(
                    child: Text(
                      'Se encuadra sola, sin bandas negras',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  TextField(
                    controller: _title,
                    decoration: const InputDecoration(labelText: 'Título'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _artist,
                    decoration: const InputDecoration(labelText: 'Artista'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _album,
                    decoration: const InputDecoration(labelText: 'Álbum'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      SizedBox(
                        width: 110,
                        child: TextField(
                          controller: _year,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Año'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: _genre,
                          decoration: const InputDecoration(
                            labelText: 'Género',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _description,
                    minLines: 1,
                    maxLines: 5,
                    keyboardType: TextInputType.multiline,
                    decoration: const InputDecoration(
                      labelText: 'Descripción',
                      hintText: 'La del vídeo o el archivo, o lo que quieras',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () async {
                              final messenger = ScaffoldMessenger.of(context);
                              setState(() => _busy = true);
                              final msg = await library.rereadTags(song);
                              if (!mounted) return;
                              _title.text = song.title;
                              _artist.text = song.artist;
                              _album.text = song.album;
                              _year.text = song.year?.toString() ?? '';
                              _genre.text = song.genre ?? '';
                              _description.text = song.description ?? '';
                              setState(() => _busy = false);
                              if (player.currentSong.value?.id == song.id) {
                                player.refreshCurrent();
                              }
                              messenger.showSnackBar(
                                SnackBar(content: Text(msg)),
                              );
                            },
                      icon: const Icon(Icons.sync_rounded),
                      label: const Text('Volver a leer los datos del archivo'),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _busy ? null : _completeOnline,
                      icon: const Icon(Icons.travel_explore_rounded),
                      label: const Text('Completar con internet (MusicBrainz)'),
                    ),
                  ),
                  const SizedBox(height: 28),
                  Text('Color', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Por defecto se saca de la portada.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      _ColorDot(
                        color: Color(song.autoColor),
                        selected: song.customColor == null,
                        icon: Icons.auto_awesome_rounded,
                        onTap: () {
                          song.customColor = null;
                          _changed();
                        },
                      ),
                      for (final c in _swatches)
                        _ColorDot(
                          color: Color(c),
                          selected: song.customColor == c,
                          onTap: () {
                            song.customColor = c;
                            _changed();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Text('Estilo visual', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(
                          'Por defecto (${settings.defaultStyle.label})',
                        ),
                        selected: song.style == null,
                        onSelected: (_) {
                          song.style = null;
                          _changed();
                        },
                      ),
                      for (final s in SongStyle.values)
                        ChoiceChip(
                          label: Text(s.label),
                          selected: song.style == s,
                          onSelected: (_) {
                            song.style = s;
                            _changed();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  Text(
                    'Volumen de esta canción',
                    style: theme.textTheme.titleMedium,
                  ),
                  Row(
                    children: [
                      const Icon(Icons.volume_down_rounded),
                      Expanded(
                        child: Slider(
                          value: song.gain,
                          max: 1,
                          divisions: 20,
                          label: '${(song.gain * 100).round()} %',
                          onChanged: (v) {
                            player.setSongGain(song, v);
                            setState(() {});
                          },
                        ),
                      ),
                      SizedBox(
                        width: 44,
                        child: Text(
                          '${(song.gain * 100).round()} %',
                          textAlign: TextAlign.end,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Text('Letra', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.lyrics_outlined),
                    title: Text(
                      song.lyricsFile == null
                          ? 'Sin letra'
                          : song.lyricsFile!.endsWith('.lrc')
                          ? 'Letra sincronizada'
                          : 'Letra en texto',
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => LyricsEditor(song: song),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  if (song.lyricsFile == null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: LrcLibButton(
                        song: song,
                        onFound: () => setState(() {}),
                      ),
                    ),
                  const SizedBox(height: 20),
                  _QualityCard(song: song),
                  const SizedBox(height: 16),
                  Text(
                    '${song.extensionLabel}${song.isVideo ? ' (vídeo, se reproduce el audio)' : ''}'
                    ' · Reproducida ${song.playCount} ${song.playCount == 1 ? 'vez' : 'veces'}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// "Calidad real" of the file (see audio_quality.dart).
class _QualityCard extends StatelessWidget {
  const _QualityCard({required this.song});
  final Song song;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final r = describeQuality(song);
    if (r == null) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.graphic_eq_rounded),
        title: const Text('Calidad real'),
        subtitle: const Text('Se medirá en cuanto Sonda analice la canción.'),
      );
    }
    final color = r.fake
        ? scheme.error
        : r.stars >= 4
        ? Colors.green.shade400
        : r.stars == 3
        ? Colors.amber.shade600
        : Colors.deepOrange.shade400;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            r.fake ? Icons.report_rounded : Icons.graphic_eq_rounded,
            color: color,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        r.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    for (var i = 0; i < 5; i++)
                      Container(
                        width: 6,
                        height: 6 + i * 2.5,
                        margin: const EdgeInsets.only(left: 2),
                        decoration: BoxDecoration(
                          color: i < r.stars
                              ? color
                              : scheme.onSurface.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(r.detail, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.color,
    required this.selected,
    required this.onTap,
    this.icon,
  });
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final onColor = color.computeLuminance() > 0.5
        ? Colors.black
        : Colors.white;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.onSurface
                : Colors.transparent,
            width: 3,
          ),
        ),
        child: selected
            ? Icon(icon ?? Icons.check_rounded, color: onColor, size: 20)
            : (icon != null
                  ? Icon(icon, color: onColor.withValues(alpha: 0.7), size: 18)
                  : null),
      ),
    );
  }
}
