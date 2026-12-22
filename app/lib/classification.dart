import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'classification_wizard.dart';
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart';
import 'ui.dart';

enum _Act { categorize, move, delete }

/// Modèles de classification personnalisés de Frigate.
class ClassificationScreen extends StatefulWidget {
  const ClassificationScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<ClassificationScreen> createState() => _ClassificationScreenState();
}

class _ClassificationScreenState extends State<ClassificationScreen> {
  late Future<List<String>> _models = classificationModels(serverId: widget.server.id);

  ServerView get server => widget.server;

  void _reload() => setState(() {
    _models = classificationModels(serverId: server.id);
  });

  Future<void> _wizard() async {
    final existing = await _models.catchError((_) => <String>[]);
    if (!mounted) return;
    final created = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => ClassificationWizard(server: server, existing: existing),
      ),
    );
    if (created == null || !mounted) return;
    _reload();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _ModelScreen(server: server, model: created),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Classification')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _wizard,
        icon: const Icon(Icons.add),
        label: const Text('Nouveau modèle'),
      ),
      body: SafeArea(
        top: false,
        child: FutureBuilder(
          future: _models,
          builder: (context, snap) {
            if (snap.hasError) return ErrorView(snap.error!, server: widget.server, onRetry: _reload);
            final models = snap.data;
            if (models == null) return const Loading();
            if (models.isEmpty) {
              return const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Aucun modèle. Touchez « Nouveau modèle » pour en créer un.'),
              );
            }
            return ListView(
              padding: const EdgeInsets.only(bottom: 96), // le bouton flottant ne cache pas le dernier modèle
              children: [
                for (final m in models)
                  ListTile(
                    leading: const Icon(Icons.model_training),
                    title: Text(m),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => _ModelScreen(server: server, model: m),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Un modèle : images récentes à classer, catégories du jeu de données, entraînement.
class _ModelScreen extends StatefulWidget {
  const _ModelScreen({required this.server, required this.model});
  final ServerView server;
  final String model;

  @override
  State<_ModelScreen> createState() => _ModelScreenState();
}

class _ModelScreenState extends State<_ModelScreen> {
  late Future<ClassificationModel> _data = _fetch();

  Future<ClassificationModel> _fetch() => classificationModel(serverId: widget.server.id, model: widget.model);
  void _reload() => setState(() => _data = _fetch());

  Future<void> _do(Future<void> Function() action, String done) async {
    if (await runAction(context, action, done)) _reload();
  }

  List<String> _cats(ClassificationModel m) => [for (final c in m.categories) c.name];

  Future<void> _recent(ClassificationModel m, LibraryImage img) async {
    final act = await imageActions<_Act>(context, img.url, 'Image récente', [
      (_Act.categorize, Icons.label_outline, 'Classer dans une catégorie'),
      (_Act.delete, Icons.delete_outline, 'Supprimer'),
    ]);
    if (!mounted || act == null) return;
    final id = widget.server.id;
    if (act == _Act.categorize) {
      final cat = await chooseName(context, 'Catégorie', _cats(m), hint: 'Nouvelle catégorie');
      if (cat == null || !mounted) return;
      await _do(
        () => categorizeImage(serverId: id, model: widget.model, category: cat, file: img.file),
        'Classée dans $cat',
      );
    } else {
      await _do(() => deleteRecentImages(serverId: id, model: widget.model, files: [img.file]), 'Image supprimée');
    }
  }

  Future<void> _dataset(ClassificationModel m, ClassCategory cat, LibraryImage img) async {
    final act = await imageActions<_Act>(context, img.url, cat.name, [
      (_Act.move, Icons.drive_file_move_outline, 'Changer de catégorie'),
      (_Act.delete, Icons.delete_outline, 'Supprimer'),
    ]);
    if (!mounted || act == null) return;
    final id = widget.server.id;
    if (act == _Act.move) {
      final to = await chooseName(context, 'Déplacer vers…', _cats(m).where((c) => c != cat.name).toList());
      if (to == null || !mounted) return;
      await _do(
        () => reclassifyDatasetImage(
          serverId: id,
          model: widget.model,
          category: cat.name,
          file: img.file,
          newCategory: to,
        ),
        'Déplacée vers $to',
      );
    } else {
      await _do(
        () => deleteDatasetImages(serverId: id, model: widget.model, category: cat.name, files: [img.file]),
        'Image supprimée',
      );
    }
  }

  Future<void> _train() async {
    if (!await confirmAction(
      context,
      'Entraîner ${widget.model} ?',
      'Frigate réentraîne le modèle avec les images classées.',
      action: 'Entraîner',
    )) {
      return;
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final msg = await trainModel(serverId: widget.server.id, model: widget.model);
      messenger.showSnackBar(SnackBar(content: Text(msg)));
      _reload();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.model),
        actions: [
          IconButton(tooltip: 'Entraîner le modèle', onPressed: _train, icon: const Icon(Icons.model_training)),
        ],
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: () async => _reload(),
          child: FutureBuilder(
            future: _data,
            builder: (context, snap) {
              if (snap.hasError) {
                return ErrorView(snap.error!, server: widget.server, onRetry: _reload);
              }
              final m = snap.data;
              if (m == null) return const Loading();
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                children: [
                  Card(
                    child: ListTile(
                      leading: Icon(m.datasetChanged ? Icons.info_outline : Icons.check_circle_outline),
                      title: Text(m.hasTrained ? 'Entraîné le ${m.lastTraining ?? '?'}' : 'Jamais entraîné'),
                      subtitle: Text(
                        m.datasetChanged
                            ? '${m.newImages} nouvelle${m.newImages > 1 ? 's' : ''} image${m.newImages > 1 ? 's' : ''} : entraînez à nouveau.'
                            : 'Le modèle est à jour.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text('Récents (${m.recent.length})', style: text.titleMedium),
                  if (m.recent.isEmpty) const Text('Aucune image à classer.'),
                  ImageGrid(urls: [for (final i in m.recent) i.url], onTap: (i) => _recent(m, m.recent[i])),
                  for (final cat in m.categories) ...[
                    const SizedBox(height: 16),
                    Text('${cat.name} (${cat.images.length})', style: text.titleMedium),
                    ImageGrid(urls: [for (final i in cat.images) i.url], onTap: (i) => _dataset(m, cat, cat.images[i])),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
