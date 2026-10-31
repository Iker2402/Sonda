import 'package:media_kit/media_kit.dart' as mk;

/// Built-in mpv scripts. The full libmpv on Windows starts each of them as
/// a Lua interpreter in its own thread, in every player; Sonda uses none.
const _unusedScripts = [
  'osc',
  'ytdl',
  'load-stats-overlay',
  'load-osd-console',
  'load-auto-profiles',
  'load-select',
  'load-positioning',
  'load-commands',
  'load-context-menu',
];

/// Makes a libmpv player lighter. Call it right after creating the player.
///
/// - Stops the built-in scripts (they unload when switched off).
/// - No cache: media_kit turns on a disk cache meant for streaming, which
///   for a local file only copies the song to a temporary file.
/// - [decorativeVideo] (the blurred video behind the menus): cheaper
///   decoding when the graphics card cannot decode it. The small artefacts
///   are invisible under the blur.
Future<void> tuneMpv(mk.Player player, {bool decorativeVideo = false}) async {
  final np = player.platform;
  if (np is! mk.NativePlayer) return;
  Future<void> set(String k, String v) async {
    try {
      if (!np.disposed) await np.setProperty(k, v);
    } catch (_) {
      // An option this libmpv does not know: nothing to switch off.
    }
  }

  for (final s in _unusedScripts) {
    await set(s, 'no');
  }
  await set('cache', 'no');
  if (decorativeVideo) {
    await set('vd-lavc-skiploopfilter', 'all');
    await set('vd-lavc-fast', 'yes');
  }
}
