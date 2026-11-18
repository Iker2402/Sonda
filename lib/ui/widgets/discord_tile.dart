import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../services/discord_presence.dart';

/// Ajustes: "Escuchando …" in Discord, and the Discord app it shows as.
class DiscordTiles extends StatelessWidget {
  const DiscordTiles({super.key});

  @override
  Widget build(BuildContext context) {
    if (!DiscordPresence.supported) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final id = settings.discordAppId;
        return Column(
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.headset_mic_outlined),
              title: const Text('Mostrar en Discord lo que escuchas'),
              subtitle: Text(
                id.isEmpty
                    ? 'Hace falta crear una vez la app «Sonda» en Discord; '
                          'toca para ver cómo'
                    : 'Tus amigos ven «Escuchando» con la canción y el tiempo, '
                          'con Discord abierto en este PC',
              ),
              value: settings.discordPresence && id.isNotEmpty,
              onChanged: (v) async {
                if (v && settings.discordAppId.isEmpty) {
                  final ok = await _askAppId(context);
                  if (!ok) return;
                }
                settings.discordPresence = v;
              },
            ),
            if (id.isNotEmpty && id != DiscordDefaults.appId)
              ListTile(
                leading: const Icon(Icons.tag_rounded),
                title: const Text('App de Discord'),
                subtitle: Text('ID $id'),
                onTap: () => _askAppId(context),
              ),
          ],
        );
      },
    );
  }
}

/// Returns true when an id was saved.
Future<bool> _askAppId(BuildContext context) async {
  final ctrl = TextEditingController(text: settings.discordAppId);
  String? error;
  final result = await showDialog<String>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, setState) {
        void save() {
          final v = ctrl.text.trim();
          if (!RegExp(r'^\d{15,22}$').hasMatch(v)) {
            setState(() => error = 'Es un número largo, solo con cifras');
            return;
          }
          Navigator.pop(d, v);
        }

        return AlertDialog(
          title: const Text('App de Discord'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Discord solo muestra lo que suena si Sonda está dada de '
                  'alta como app. Se hace una vez:\n\n'
                  '1. Entra en discord.com/developers/applications con tu '
                  'cuenta y toca «New Application».\n'
                  '2. Nombre: «Sonda» (es lo que verán tus amigos).\n'
                  '3. Si quieres la imagen: Rich Presence › Art Assets, sube '
                  'el icono de Sonda con el nombre «sonda».\n'
                  '4. En General Information copia el «Application ID» y '
                  'pégalo aquí.\n\n'
                  'Ese número no es secreto: solo le dice a Discord qué app '
                  'es. Sonda habla con el Discord de este PC, no envía nada '
                  'a internet.',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  autocorrect: false,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Application ID',
                    hintText: '1300000000000000000',
                    errorText: error,
                  ),
                  onSubmitted: (_) => save(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: const Text('Cancelar'),
            ),
            FilledButton(onPressed: save, child: const Text('Guardar')),
          ],
        );
      },
    ),
  );
  if (result == null) return false;
  settings.discordAppId = result;
  return true;
}
