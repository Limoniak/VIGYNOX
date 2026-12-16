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

/// Choisit un nom existant ou en saisit un nouveau (visage, catégorie).
Future<String?> chooseName(BuildContext context, String title, List<String> options, {String hint = 'Nouveau nom'}) {
  final field = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 360,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final o in options) ListTile(title: Text(o), onTap: () => Navigator.pop(context, o)),
            TextField(
              controller: field,
              decoration: InputDecoration(labelText: hint),
              onSubmitted: (v) => Navigator.pop(context, v.trim().isEmpty ? null : v.trim()),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
        FilledButton(
          onPressed: () => Navigator.pop(context, field.text.trim().isEmpty ? null : field.text.trim()),
          child: const Text('Valider'),
        ),
      ],
    ),
  );
}

/// Saisie d'un texte (une ligne ou plusieurs). Rend le texte, éventuellement vide, ou null si annulé.
Future<String?> editText(
  BuildContext context,
  String title,
  String initial, {
  String? label,
  int maxLines = 1,
  int? maxLength,
  String action = 'Enregistrer',
}) async {
  final field = TextEditingController(text: initial);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 400,
        child: TextField(
          controller: field,
          autofocus: true,
          minLines: 1,
          maxLines: maxLines,
          maxLength: maxLength,
          decoration: InputDecoration(labelText: label),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
      ],
    ),
  );
  final text = field.text.trim();
  field.dispose();
  return ok == true ? text : null;
}

/// Grille de petites images ; `onTap` reçoit l'index.
class ImageGrid extends StatelessWidget {
  const ImageGrid({super.key, required this.urls, required this.onTap, this.captions});
  final List<String> urls;
  final List<String>? captions;
  final void Function(int) onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 120,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
      ),
      itemCount: urls.length,
      itemBuilder: (context, i) => Material(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onTap(i),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.network(urls[i], fit: BoxFit.cover, cacheWidth: 240, errorBuilder: (_, _, _) => const SizedBox()),
              if (captions != null)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ColoredBox(
                    color: Colors.black54,
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Text(
                        captions![i],
                        style: const TextStyle(color: Colors.white, fontSize: 11),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Feuille d'actions sous une image agrandie. Renvoie la valeur choisie.
Future<T?> imageActions<T>(BuildContext context, String imageUrl, String title, List<(T, IconData, String)> items) {
  return showModalBottomSheet<T>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: Image.network(imageUrl, fit: BoxFit.contain, errorBuilder: (_, _, _) => const SizedBox()),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
          for (final (value, icon, label) in items)
            ListTile(leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(context, value)),
        ],
      ),
    ),
  );
}
