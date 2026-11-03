import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../models/song.dart';
import '../library_service.dart';
import '../separation_service.dart';
import 'fusion_session.dart';
import 'mashup_plan.dart';

/// A fusion being saved, and how it ended.
class FusionSaveJob {
  FusionSaveJob(this.a, this.b);
  final Song a, b;

  double progress = 0;
  String what = 'Preparando';
  bool running = true;

  /// Set when it ended: the new song (and 'audio' when only the sound
  /// could be saved), or that it failed or was cancelled.
  Song? result;
  String? level;
  bool failed = false;
  bool cancelled = false;
}

/// Fusions go on while the rest of the app is used. The session (songs
/// decoded, split and analysed) lives here, not in the fusion screen: it
/// stays while the screen is open or while something is still being made
/// (a split, a save), so leaving the screen stops nothing. The save runs
/// here too, and [finished] announces it to the whole app.
class FusionJobs extends ChangeNotifier {
  FusionJobs(this.library, this.separation);

  final LibraryService library;
  final SeparationService separation;

  FusionSession? _session;
  int _screens = 0;

  /// What was chosen on the screen, to find it again when coming back.
  Song? songA, songB;
  MashupLength length = MashupLength.normal;
  int seed = 0;

  /// The fusion being saved, if any.
  FusionSaveJob? job;

  /// Each save that ends (done or failed; not a cancelled one), for the
  /// notice that shows anywhere in the app.
  final ValueNotifier<FusionSaveJob?> finished = ValueNotifier(null);

  bool get screenOpen => _screens > 0;
  bool get saving => job?.running ?? false;

  /// The fusion screen opened: the session it works with (the one still
  /// alive from before, if any).
  FusionSession attach() {
    _screens++;
    var s = _session;
    if (s == null) {
      s = _session = FusionSession(library, separation);
      s.addListener(_sessionChanged);
    }
    notifyListeners();
    return s;
  }

  /// The fusion screen closed. What is running goes on.
  void detach() {
    _screens = max(0, _screens - 1);
    notifyListeners();
    _maybeClose();
  }

  // Not during the session's own notification: it cannot be disposed
  // from inside it.
  void _sessionChanged() => Future.microtask(_maybeClose);

  /// Once nothing needs it (no screen, nothing being made), the session
  /// goes, and with it the decoded songs. The split parts stay kept by
  /// [SeparationService], so coming back finds them ready.
  void _maybeClose() {
    final s = _session;
    if (s == null || _screens > 0 || saving || s.busy) return;
    _session = null;
    s.removeListener(_sessionChanged);
    s.dispose();
  }

  /// Saves the fusion of [a] and [b] as a new song, in the background.
  Future<void> save(FusionTrack a, FusionTrack b, MashupPlan plan) async {
    final s = _session;
    if (s == null || saving) return;
    final j = FusionSaveJob(a.song, b.song);
    job = j;
    notifyListeners();
    try {
      final r = await s.save(
        a,
        b,
        plan,
        onProgress: (d, what) {
          j.progress = d;
          j.what = what;
          notifyListeners();
        },
      );
      j.result = r.song;
      j.level = r.level;
    } on FusionCancelled {
      j.cancelled = true;
    } catch (e) {
      debugPrint('Fusion save failed: $e');
      j.failed = true;
    }
    j.running = false;
    job = null;
    notifyListeners();
    if (!j.cancelled) finished.value = j;
    _maybeClose();
  }

  /// Stops the save in progress.
  Future<void> cancel() async {
    if (!saving) return;
    await _session?.cancel();
  }
}
