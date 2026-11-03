import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'widgets/cover_art.dart';

enum _Period { mes, anio, siempre }

/// What you listened to: plays, time, your top songs and artists.
class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key});

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  _Period _period = _Period.mes;

  static const _months = [
    'enero', 'febrero', 'marzo', 'abril', 'mayo', 'junio', 'julio', //
    'agosto', 'septiembre', 'octubre', 'noviembre', 'diciembre',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final from = switch (_period) {
      _Period.mes => DateTime(now.year, now.month),
      _Period.anio => DateTime(now.year),
      _Period.siempre => DateTime(1970),
    };
    final fromSec = from.millisecondsSinceEpoch ~/ 1000;

    // Plays per song in the period. «Siempre» uses each song's total count,
    // which goes back further than the play log.
    final counts = <String, int>{};
    if (_period == _Period.siempre) {
      for (final s in library.allSongs) {
        if (s.playCount > 0) counts[s.id] = s.playCount;
      }
    } else {
      for (final e in library.plays) {
        if (e.at >= fromSec) counts[e.id] = (counts[e.id] ?? 0) + 1;
      }
    }
    final songs = <(Song, int)>[
      for (final e in counts.entries)
        if (library.byId(e.key) case final s?) (s, e.value),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    final total = songs.fold<int>(0, (a, e) => a + e.$2);
    final minutes = songs.fold<double>(
      0,
      (a, e) => a + e.$1.durationMs * e.$2 / 60000,
    );
    final artists = <String, int>{};
    for (final (s, n) in songs) {
      final a = s.artist.trim();
      if (a.isEmpty) continue;
      artists[a] = (artists[a] ?? 0) + n;
    }
    final topArtists = artists.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final title = switch (_period) {
      _Period.mes => 'Tu ${_months[now.month - 1]}',
      _Period.anio => 'Tu ${now.year}',
      _Period.siempre => 'Desde siempre',
    };

    return Scaffold(
      appBar: AppBar(title: const Text('Estadísticas')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          SegmentedButton<_Period>(
            segments: const [
              ButtonSegment(value: _Period.mes, label: Text('Este mes')),
              ButtonSegment(value: _Period.anio, label: Text('Este año')),
              ButtonSegment(value: _Period.siempre, label: Text('Siempre')),
            ],
            selected: {_period},
            onSelectionChanged: (s) => setState(() => _period = s.first),
          ),
          const SizedBox(height: 20),
          Text(title, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _Number(value: '$total', label: 'reproducciones'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _Number(
                  value: minutes >= 120
                      ? '${(minutes / 60).toStringAsFixed(minutes >= 600 ? 0 : 1)} h'
                      : '${minutes.round()} min',
                  label: 'de música',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _Number(value: '${songs.length}', label: 'canciones'),
              ),
            ],
          ),
          if (songs.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Text(
                'Todavía no hay nada que contar en este periodo. '
                '¡Dale al play!',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge,
              ),
            )
          else ...[
            const SizedBox(height: 24),
            Text('Tus canciones', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            for (final (i, (s, n)) in songs.take(10).indexed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 26,
                      child: Text(
                        '${i + 1}',
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                    CoverArt(song: s, size: 44, radius: 10),
                  ],
                ),
                title: Text(
                  s.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(s.artist, maxLines: 1),
                trailing: Text('$n ${n == 1 ? 'vez' : 'veces'}'),
                onTap: () =>
                    player.playSongs(songs.map((e) => e.$1).toList(), start: i),
              ),
            if (topArtists.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text('Tus artistas', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              for (final (i, e) in topArtists.take(8).indexed)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: SizedBox(
                    width: 26,
                    child: Text(
                      '${i + 1}',
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                  title: Text(e.key),
                  trailing: Text(
                    '${e.value} ${e.value == 1 ? 'reproducción' : 'reproducciones'}',
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

class _Number extends StatelessWidget {
  const _Number({required this.value, required this.label});
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: theme.textTheme.headlineSmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          Text(label, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}
