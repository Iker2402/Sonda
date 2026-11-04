import 'package:flutter/material.dart';

import '../app_state.dart';
import '../services/sync_service.dart';

/// Wi-Fi sync between this device and another one running Sonda.
class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key});

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  @override
  void initState() {
    super.initState();
    sync.start();
  }

  @override
  void dispose() {
    sync.stop();
    super.dispose();
  }

  Future<void> _connect(SyncPeer peer) async {
    // Paired: no code needed.
    final paired = sync.isPaired(peer);
    final code = paired ? '' : await _askCode(context, peer.name);
    if (code == null || !mounted) return;
    try {
      final summary = paired
          ? await sync.syncNow(peer)
          : await sync.syncWith(peer, code);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Listo: ${summary.text}')));
    } on SyncException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _connectByAddress() async {
    final ctrl = TextEditingController();
    final address = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Conectar por IP'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'IP del otro dispositivo',
            hintText: '192.168.1.20',
          ),
          onSubmitted: (v) => Navigator.pop(d, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, ctrl.text.trim()),
            child: const Text('Seguir'),
          ),
        ],
      ),
    );
    if (address == null || address.isEmpty) return;
    await _connect(
      SyncPeer(name: address, address: address, port: sync.httpPort),
    );
  }

  Future<void> _forget(SyncPair pair) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('¿Olvidar ${pair.name}?'),
        content: const Text(
          'Dejarán de sincronizarse solos. Para volver a emparejarlos, '
          'sincroniza otra vez con el código.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: const Text('Olvidar'),
          ),
        ],
      ),
    );
    if (ok == true) await sync.forget(pair.id);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([sync, settings]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final progress = sync.progress;
        return Scaffold(
          appBar: AppBar(title: const Text('Sincronizar por Wi-Fi')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              Text(
                'Abre esta pantalla en los dos dispositivos, conectados a la misma Wi-Fi. '
                'Toca el otro dispositivo cuando aparezca y escribe el código que muestra. '
                'Se copian en los dos sentidos las canciones que falten (con portadas, letras y espectro), '
                'las listas y las favoritas. Nunca se borra nada en el otro.\n\n'
                'Esa primera vez los deja emparejados: desde entonces se sincronizan solos '
                'cuando los dos tienen Sonda abierta en la misma Wi-Fi, sin código.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Este dispositivo: ${sync.deviceName}',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 10),
                      Text('Código', style: theme.textTheme.labelLarge),
                      Text(
                        sync.code.isEmpty
                            ? '— — —'
                            : '${sync.code.substring(0, 3)} ${sync.code.substring(3)}',
                        style: theme.textTheme.displaySmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: scheme.primary,
                          letterSpacing: 4,
                        ),
                      ),
                      if (sync.localAddress != null)
                        Text(
                          'IP: ${sync.localAddress}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      if (sync.lastError != null && !sync.running)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            sync.lastError!,
                            style: TextStyle(color: scheme.error),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _AutoSyncCard(onForget: _forget),
              const SizedBox(height: 20),
              if (progress != null) ...[
                Text(progress.label, style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: progress.total == 0
                      ? null
                      : progress.done / progress.total,
                ),
                if (progress.total > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '${progress.done} de ${progress.total}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                const SizedBox(height: 20),
              ] else if (sync.lastSummary != null) ...[
                ListTile(
                  leading: Icon(
                    Icons.check_circle_rounded,
                    color: scheme.primary,
                  ),
                  title: const Text('Sincronización terminada'),
                  subtitle: Text(sync.lastSummary!.text),
                ),
                const SizedBox(height: 8),
              ] else if (sync.lastError != null && sync.running) ...[
                ListTile(
                  leading: Icon(
                    Icons.error_outline_rounded,
                    color: scheme.error,
                  ),
                  title: Text(sync.lastError!),
                ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  Text(
                    'Dispositivos encontrados',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(width: 12),
                  if (sync.running && progress == null)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (sync.peers.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'Buscando… Abre esta misma pantalla en el otro dispositivo. '
                    'Si no aparece en unos segundos, usa «Conectar por IP» con la IP que muestra el otro.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              for (final peer in sync.peers)
                Card(
                  child: ListTile(
                    leading: Icon(
                      peer.name.startsWith('PC')
                          ? Icons.computer_rounded
                          : Icons.smartphone_rounded,
                    ),
                    title: Text(peer.name),
                    subtitle: Text(
                      sync.isPaired(peer)
                          ? 'Emparejado · toca para sincronizar ahora'
                          : peer.address,
                    ),
                    trailing: const Icon(Icons.sync_rounded),
                    enabled: progress == null,
                    onTap: () => _connect(peer),
                  ),
                ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: progress == null ? _connectByAddress : null,
                icon: const Icon(Icons.lan_outlined),
                label: const Text('Conectar por IP'),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The switch for the automatic sync and the paired devices.
class _AutoSyncCard extends StatelessWidget {
  const _AutoSyncCard({required this.onForget});
  final Future<void> Function(SyncPair pair) onForget;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pairs = sync.pairs;
    final nearby = {for (final peer in sync.peers) ?peer.id};
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.sync_lock_rounded),
            title: const Text('Sincronizar sola en la misma Wi-Fi'),
            subtitle: Text(
              pairs.isEmpty
                  ? 'Cuando sincronices una vez con otro dispositivo quedará emparejado.'
                  : 'Con los emparejados, en cuanto los dos tengan Sonda abierta '
                        '(en el móvil, en pantalla). Lo que borres aquí no vuelve.',
            ),
            value: settings.autoSync,
            onChanged: (v) {
              settings.autoSync = v;
              sync.refreshAuto();
            },
          ),
          for (final pair in pairs)
            ListTile(
              leading: Icon(
                pair.name.startsWith('PC')
                    ? Icons.computer_rounded
                    : Icons.smartphone_rounded,
              ),
              title: Text(pair.name),
              subtitle: Text(
                nearby.contains(pair.id)
                    ? 'Emparejado · en esta Wi-Fi ahora'
                    : 'Emparejado',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              trailing: TextButton(
                onPressed: () => onForget(pair),
                child: const Text('Olvidar'),
              ),
            ),
        ],
      ),
    );
  }
}

Future<String?> _askCode(BuildContext context, String name) {
  final ctrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text('Código de $name'),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        maxLength: 6,
        style: const TextStyle(fontSize: 24, letterSpacing: 6),
        decoration: const InputDecoration(hintText: '000000', counterText: ''),
        onSubmitted: (v) => Navigator.pop(d, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(d),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(d, ctrl.text.trim()),
          child: const Text('Sincronizar'),
        ),
      ],
    ),
  );
}
