import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../app_state.dart';
import '../../services/updates.dart';
import '../app.dart';
import '../whats_new.dart';

/// What the updates are doing, for the tiles in Ajustes and the notice.
class UpdateState extends ChangeNotifier {
  bool checking = false;
  UpdateInfo? available;
  bool upToDate = false;
  String? error;

  /// 0-1 while the new version downloads.
  double? downloading;

  void _set(void Function() change) {
    change();
    notifyListeners();
  }

  /// Asks GitHub now. Returns what it found (null: up to date or error).
  Future<UpdateInfo?> checkNow() async {
    if (checking) return available;
    _set(() {
      checking = true;
      error = null;
    });
    try {
      final found = await Updates.check(current: await appVersion());
      settings.lastUpdateCheck = DateTime.now().millisecondsSinceEpoch;
      _set(() {
        available = found;
        upToDate = found == null;
      });
      return found;
    } on UpdateException catch (e) {
      _set(() => error = e.message);
    } on SocketException {
      _set(() => error = 'Sin internet: no se pudo mirar');
    } on TimeoutException {
      _set(() => error = 'GitHub tarda en responder; prueba más tarde');
    } catch (e) {
      _set(() => error = 'No se pudo mirar: $e');
    } finally {
      _set(() => checking = false);
    }
    return null;
  }

  /// At start: at most twice a day, and only with the switch on.
  Future<void> checkByItself() async {
    if (!Updates.supported || !settings.updateCheck) return;
    final since =
        DateTime.now().millisecondsSinceEpoch - settings.lastUpdateCheck;
    if (since < const Duration(hours: 12).inMilliseconds) return;
    final found = await checkNow();
    if (found == null) return;
    appMessenger.currentState?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 10),
        content: Text('Hay una versión nueva de Sonda: ${found.version}'),
        action: SnackBarAction(
          label: 'Ver',
          onPressed: () {
            final context = appNavigator.currentContext;
            if (context != null) unawaited(showUpdateDialog(context));
          },
        ),
      ),
    );
  }

  /// Downloads and installs [available].
  Future<void> install() async {
    final u = available;
    if (u == null || downloading != null) return;
    _set(() {
      downloading = 0;
      error = null;
    });
    try {
      final file = await Updates.download(
        u,
        dir: Updates.downloadDir(await getTemporaryDirectory()),
        onProgress: (x) {
          if (x - (downloading ?? 0) >= 0.01 || x >= 1) {
            _set(() => downloading = x);
          }
        },
      );
      // Everything saved before this copy of Sonda is replaced.
      await library.saveNow();
      await Updates.install(file);
    } on UpdateException catch (e) {
      _set(() => error = e.message);
    } catch (e) {
      _set(() => error = 'No se pudo actualizar: $e');
    } finally {
      _set(() => downloading = null);
    }
  }
}

final updateState = UpdateState();

/// Ajustes › Acerca de: look for a new version and the automatic notice.
class UpdateTiles extends StatelessWidget {
  const UpdateTiles({super.key});

  @override
  Widget build(BuildContext context) {
    if (!Updates.supported) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([updateState, settings]),
      builder: (context, _) {
        final s = updateState;
        final String status;
        if (s.downloading != null) {
          status = 'Descargando… ${(s.downloading! * 100).round()} %';
        } else if (s.checking) {
          status = 'Mirando en GitHub…';
        } else if (s.error != null) {
          status = s.error!;
        } else if (s.available != null) {
          status = 'Hay una versión nueva: ${s.available!.version}';
        } else if (s.upToDate) {
          status = 'Tienes la última versión';
        } else {
          status = 'Toca para mirar si hay una versión nueva';
        }
        return Column(
          children: [
            ListTile(
              leading: Icon(
                s.available != null
                    ? Icons.system_update_rounded
                    : Icons.update_rounded,
              ),
              title: const Text('Buscar actualizaciones'),
              subtitle: Text(status),
              trailing: s.checking
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: () async {
                final found = s.available ?? await s.checkNow();
                if (found != null && context.mounted) {
                  await showUpdateDialog(context);
                }
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.notifications_active_outlined),
              title: const Text('Avisar de versiones nuevas'),
              subtitle: const Text(
                'Al abrir Sonda, como mucho dos veces al día',
              ),
              value: settings.updateCheck,
              onChanged: (v) => settings.updateCheck = v,
            ),
          ],
        );
      },
    );
  }
}

/// The new version, what it brings, and «Actualizar».
Future<void> showUpdateDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (d) => ListenableBuilder(
      listenable: updateState,
      builder: (context, _) {
        final s = updateState;
        final u = s.available;
        final theme = Theme.of(context);
        if (u == null) {
          return AlertDialog(
            title: const Text('Tienes la última versión'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(d),
                child: const Text('Vale'),
              ),
            ],
          );
        }
        final mb = u.size > 0
            ? ' (${(u.size / 1e6).toStringAsFixed(0)} MB)'
            : '';
        return AlertDialog(
          title: Text('Sonda ${u.version}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  u.notes.isEmpty ? 'Hay una versión nueva.' : u.notes,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                Text(
                  Platform.isAndroid
                      ? 'Se descarga ${u.assetName}$mb y el móvil te pedirá '
                            'confirmar la actualización. No se pierde nada.'
                      : 'Se descarga ${u.assetName}$mb, Sonda se cierra y se '
                            'abre ya actualizada. No se pierde nada.',
                  style: theme.textTheme.bodySmall,
                ),
                if (s.downloading != null) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: s.downloading),
                ],
                if (s.error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    s.error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: const Text('Más tarde'),
            ),
            FilledButton(
              onPressed: s.downloading != null ? null : s.install,
              child: const Text('Actualizar'),
            ),
          ],
        );
      },
    ),
  );
}
