import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'tv.dart';
import 'servers.dart' show describeError, platform;
import 'src/rust/api/control.dart';
import 'src/rust/api/core.dart';
import 'ui.dart';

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
    HapticFeedback.lightImpact(); // l'écriture dans Frigate est faite : on le sent
    messenger.hideCurrentSnackBar(); // le dernier résultat remplace le précédent au lieu d'attendre
    messenger.showSnackBar(SnackBar(content: Text(done)));
    return true;
  } catch (e) {
    messenger.hideCurrentSnackBar();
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

/// Télécharge une capture ou une vidéo Frigate, puis la partage ou l'enregistre dans la galerie.
Future<void> shareMedia(BuildContext context, String url, String name, String mime, {bool save = false}) async {
  final messenger = ScaffoldMessenger.of(context);
  final done = messenger.showSnackBar(
    SnackBar(
      content: Text(mime.startsWith('video/') ? 'Téléchargement de la vidéo…' : 'Téléchargement…'),
      duration: const Duration(minutes: 10),
    ),
  );
  try {
    final ok =
        await platform.invokeMethod<bool>('media', {'url': url, 'name': name, 'mime': mime, 'save': save}) ?? false;
    done.close();
    if (save) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Enregistré dans la galerie (dossier Frigate)'
                : 'Galerie : Android 10 ou plus requis. Utilisez Partager.',
          ),
        ),
      );
    }
  } catch (e) {
    done.close();
    messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
  }
}

/// Média proposé au partage : libellé (« la capture »), URL locale, nom de fichier, type MIME.
typedef MediaFile = ({String what, String url, String name, String mime});

/// Menu « Partager / Enregistrer » d'un ou plusieurs médias ; rien sans média.
Widget mediaMenu(List<MediaFile> files) => files.isEmpty
    ? const SizedBox.shrink()
    : Builder(
        builder: (context) => PopupMenuButton<(MediaFile, bool)>(
          tooltip: 'Partager ou enregistrer',
          icon: const Icon(Icons.share_outlined),
          onSelected: (c) => shareMedia(context, c.$1.url, c.$1.name, c.$1.mime, save: c.$2),
          itemBuilder: (_) => [
            for (final f in files) ...[
              PopupMenuItem(
                value: (f, false),
                child: ListTile(leading: const Icon(Icons.share_outlined), title: Text('Partager ${f.what}')),
              ),
              PopupMenuItem(
                value: (f, true),
                child: ListTile(leading: const Icon(Icons.download_outlined), title: Text('Enregistrer ${f.what}')),
              ),
            ],
          ],
        ),
      );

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
  // Pas de dispose : le dialogue relit le champ pendant son animation de fermeture.
  return ok == true ? field.text.trim() : null;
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
      itemBuilder: (context, i) => FocusRing(
        radius: 12,
        child: Material(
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
      ),
    );
  }
}

/// Feuille d'actions, qui défile quand la place manque. Renvoie la valeur choisie.
Future<T?> pickAction<T>(
  BuildContext context,
  String title,
  List<(T, IconData, String)> items, {
  String? subtitle,
  Widget? header,
}) => showModalBottomSheet<T>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?header,
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
          ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(subtitle, textAlign: TextAlign.center),
            ),
          for (final (value, icon, label) in items)
            ListTile(leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(context, value)),
        ],
      ),
    ),
  ),
);

/// Les mêmes actions sous une image agrandie.
Future<T?> imageActions<T>(BuildContext context, String imageUrl, String title, List<(T, IconData, String)> items) =>
    pickAction(
      context,
      title,
      items,
      header: Container(
        constraints: BoxConstraints(maxHeight: imageMaxHeight(context)),
        padding: const EdgeInsets.only(bottom: 8),
        child: Image.network(imageUrl, fit: BoxFit.contain, errorBuilder: (_, _, _) => const SizedBox()),
      ),
    );
