import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';

/// Shows the technical detail of playback errors so they can be copied and
/// sent. With [only], just that one; otherwise the saved list.
Future<void> showPlaybackErrors(BuildContext context, {String? only}) {
  final lines = only != null ? [only] : settings.playbackErrors;
  final text = lines.join('\n\n');
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.bug_report_outlined),
      title: Text(
        only != null ? 'Detalles del error' : 'Errores de reproducción',
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: lines.isEmpty
              ? const Text('No hay errores guardados.')
              : SelectableText(
                  text,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
        ),
      ),
      actions: [
        if (only == null && lines.isNotEmpty)
          TextButton(
            onPressed: () {
              settings.playbackErrors = const [];
              Navigator.pop(context);
            },
            child: const Text('Borrar'),
          ),
        if (lines.isNotEmpty)
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('Copiado')));
            },
            child: const Text('Copiar'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    ),
  );
}
