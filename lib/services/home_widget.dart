import 'dart:io';

import 'package:flutter/services.dart';

import '../models/song.dart';
import 'audio_handler.dart';
import 'library_service.dart';

/// Android: keeps the home screen widget showing what is playing.
class HomeWidgetSync {
  HomeWidgetSync(this.player, this.library);
  final MusicHandler player;
  final LibraryService library;

  static const _channel = MethodChannel('sonda/widget');
  static bool get supported => Platform.isAndroid;

  String? _sent;

  void start() {
    if (!supported) return;
    player.currentSong.addListener(_send);
    // Edits of the current song (title, cover) come through the library.
    library.addListener(_send);
    player.playbackState
        .map((s) => s.playing)
        .distinct()
        .listen((_) => _send());
    _send();
  }

  void _send() {
    final Song? s = player.currentSong.value;
    final playing = player.playing;
    final cover = s == null ? null : library.coverPath(s);
    final key = '${s?.id}|${s?.title}|${s?.artist}|$playing|$cover';
    if (key == _sent) return; // nothing changed: no work for the launcher
    _sent = key;
    _channel
        .invokeMethod('update', {
          'title': s?.title ?? '',
          'artist': s?.artist ?? '',
          'playing': playing,
          'cover': cover,
        })
        .catchError((_) => null);
  }
}
