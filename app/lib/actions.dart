import 'package:material_ui/material_ui.dart';

import 'servers.dart' show describeError;
import 'src/rust/api/control.dart';
import 'src/rust/api/core.dart';

/// Demande confirmation avant une action qui modifie Frigate.
Future<bool> confirmAction(BuildContext context, String title, String body, {String action = 'Confirmer'}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
      ],
    ),
  );
  return ok ?? false;
}

/// Lance l'action et affiche le résultat (ou l'erreur) en bas de l'écran. Vrai si réussi.
Future<bool> runAction(BuildContext context, Future<void> Function() action, String done) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await action();
    messenger.showSnackBar(SnackBar(content: Text(done)));
    return true;
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
    return false;
  }
}

/// Demande un nom puis lance un export Frigate de la plage.
Future<void> exportRange(BuildContext context, ServerView server, String camera, double start, double end) async {
  final name = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Exporter vers Frigate'),
      content: TextField(
        controller: name,
        autofocus: true,
        maxLength: 256,
        decoration: const InputDecoration(labelText: 'Nom (facultatif)'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Exporter')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  await runAction(
    context,
    () => createExport(serverId: server.id, camera: camera, start: start, end: end, name: name.text),
    'Export lancé : il apparaîtra dans Explore › Exports.',
  );
}
