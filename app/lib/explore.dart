import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'classification.dart';
import 'faces.dart';
import 'player.dart';
import 'review.dart';
import 'servers.dart' show describeError;
import 'src/rust/api/browse.dart';
import 'src/rust/api/control.dart';
import 'src/rust/api/core.dart';

/// Objets suivis : les plus récents, filtrés par objet ou caméra, ou recherche sémantique.
class ExploreScreen extends StatefulWidget {
  const ExploreScreen({super.key, required this.server, required this.title});
  final ServerView? server;
  final Widget title;

  @override
  State<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends State<ExploreScreen> {
  String? _camera;
  String? _label;
  String _query = '';
  List<CameraView> _cameras = [];
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _loadCameras();
  }

  @override
  void didUpdateWidget(ExploreScreen old) {
    super.didUpdateWidget(old);
    if (widget.server?.id != old.server?.id) {
      _camera = _label = null;
      _query = '';
      _loadCameras();
    }
  }

  void _loadCameras() {
    final s = widget.server;
    _cameras = [];
    if (s == null) return;
    listCameras(serverId: s.id).then((c) {
      if (mounted) setState(() => _cameras = c);
    }, onError: (_) {}); // la grille affiche déjà l'erreur
  }

  void _set(VoidCallback change) => setState(() {
    change();
    _generation++;
  });

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    final labels = {for (final c in _cameras) ...c.labels}.toList()..sort();
    return Scaffold(
      appBar: AppBar(
        title: widget.title,
        actions: [
          if (server != null)
            IconButton(
              tooltip: 'Exports',
              icon: const Icon(Icons.video_library_outlined),
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => ExportsScreen(server: server))),
            ),
          if (server != null)
            PopupMenuButton<int>(
              tooltip: 'Plus',
              onSelected: (i) => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => i == 0 ? FaceLibraryScreen(server: server) : ClassificationScreen(server: server),
                ),
              ),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 0,
                  child: ListTile(leading: Icon(Icons.face), title: Text('Visages')),
                ),
                PopupMenuItem(
                  value: 1,
                  child: ListTile(leading: Icon(Icons.category_outlined), title: Text('Classification')),
                ),
              ],
            ),
        ],
      ),
      body: server == null
          ? const Center(child: Text('Ajoutez un serveur dans l\'onglet Serveurs.'))
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: SearchBar(
                    hintText: 'Rechercher (ex. « voiture rouge »)',
                    leading: const Icon(Icons.search),
                    onSubmitted: (q) => _set(() => _query = q.trim()),
                    trailing: [
                      if (_query.isNotEmpty)
                        IconButton(
                          tooltip: 'Effacer la recherche',
                          icon: const Icon(Icons.close),
                          onPressed: () => _set(() => _query = ''),
                        ),
                    ],
                  ),
                ),
                if (_query.isEmpty)
                  SizedBox(
                    height: 48,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        _chip('Toutes les caméras', _camera == null, () => _set(() => _camera = null)),
                        for (final c in _cameras) _chip(c.name, _camera == c.name, () => _set(() => _camera = c.name)),
                      ],
                    ),
                  ),
                if (_query.isEmpty && labels.isNotEmpty)
                  SizedBox(
                    height: 48,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        _chip('Tous les objets', _label == null, () => _set(() => _label = null)),
                        for (final l in labels) _chip(l, _label == l, () => _set(() => _label = l)),
                      ],
                    ),
                  ),
                Expanded(
                  child: EventGrid(
                    key: ValueKey('${server.id}/$_generation'),
                    server: server,
                    load: (before) => _query.isNotEmpty
                        ? (before == null
                              ? searchEvents(serverId: server.id, query: _query, limit: 50)
                              : Future.value(<EventView>[])) // la recherche n'est pas paginée
                        : listEvents(serverId: server.id, camera: _camera, label: _label, before: before, limit: 50),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: ChoiceChip(label: Text(label), selected: selected, onSelected: (_) => onTap()),
  );
}

/// Grille d'objets suivis chargée page par page. `load(before)` : page plus ancienne que `before`.
class EventGrid extends StatefulWidget {
  const EventGrid({super.key, required this.server, required this.load});
  final ServerView server;
  final Future<List<EventView>> Function(double? before) load;

  @override
  State<EventGrid> createState() => _EventGridState();
}

class _EventGridState extends State<EventGrid> {
  final _scroll = ScrollController();
  final _items = <EventView>[];
  bool _loading = false;
  bool _done = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 600) _more();
    });
    _more();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _more() async {
    if (_loading || _done) return;
    setState(() => _loading = true);
    try {
      final page = await widget.load(_items.lastOrNull?.startTime);
      if (!mounted) return;
      setState(() {
        _items.addAll(page);
        _done = page.isEmpty;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget footer;
    if (_error != null) {
      footer = Column(
        children: [
          Text(describeError(_error!), textAlign: TextAlign.center),
          TextButton(onPressed: _more, child: const Text('Réessayer')),
        ],
      );
    } else if (_loading) {
      footer = const Center(child: CircularProgressIndicator());
    } else if (_items.isEmpty) {
      footer = const Center(child: Text('Rien à afficher.'));
    } else {
      footer = const SizedBox.shrink();
    }
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 220,
              childAspectRatio: 0.85,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: _items.length,
            itemBuilder: (context, i) => _EventTile(
              server: widget.server,
              event: _items[i],
              onDeleted: () => setState(() => _items.removeAt(i)),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(padding: const EdgeInsets.all(24), child: footer),
        ),
      ],
    );
  }
}

class _EventTile extends StatelessWidget {
  const _EventTile({required this.server, required this.event, required this.onDeleted});
  final ServerView server;
  final EventView event;
  final VoidCallback onDeleted;

  @override
  Widget build(BuildContext context) {
    final e = event;
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final start = localTime(e.startTime);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => EventScreen(server: server, event: e),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Image.network(
                e.imageUrl,
                width: double.infinity,
                fit: BoxFit.cover,
                cacheWidth: 400,
                errorBuilder: (_, _, _) => ColoredBox(color: colors.surfaceContainerHighest),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(eventTitle(e), style: text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(
                    '${e.camera} · ${dayLabel(start, DateTime.now())} ${hourMinute(start)}',
                    style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Un objet suivi : capture, score, zones, description GenAI, clip, objets semblables.
class EventScreen extends StatelessWidget {
  const EventScreen({super.key, required this.server, required this.event});
  final ServerView server;
  final EventView event;

  @override
  Widget build(BuildContext context) {
    final e = event;
    final text = Theme.of(context).textTheme;
    final start = localTime(e.startTime);
    final end = e.endTime;
    final when = '${e.camera} · ${dayLabel(start, DateTime.now())} ${hourMinute(start)}';
    return Scaffold(
      appBar: AppBar(
        title: Text(eventTitle(e)),
        actions: [
          IconButton(
            tooltip: 'Supprimer',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              if (!await confirmAction(
                context,
                'Supprimer cet objet ?',
                'La capture et le clip de cet objet seront effacés de Frigate.',
                action: 'Supprimer',
              )) {
                return;
              }
              if (!context.mounted) return;
              final ok = await runAction(context, () => deleteEvent(serverId: server.id, id: e.id), 'Objet supprimé');
              if (ok && context.mounted) Navigator.of(context).pop(true);
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: InteractiveViewer(
              maxScale: 5,
              child: Image.network(
                e.imageUrl,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const SizedBox(height: 120),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(when, style: text.titleMedium),
          if (end != null) Text('Durée : ${durationLabel(end - e.startTime)}'),
          if (eventMeta(e).isNotEmpty) Text(eventMeta(e)),
          if (e.description != null) ...[const SizedBox(height: 12), Text(e.description!)],
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (e.hasClip)
                FilledButton.icon(
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Lire le clip'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => VodScreen(
                        title: eventTitle(e),
                        subtitle: when,
                        startTime: e.startTime - clipPadding,
                        url: reviewClipUrl(
                          serverId: server.id,
                          camera: e.camera,
                          startTime: e.startTime,
                          endTime: e.endTime,
                        ),
                      ),
                    ),
                  ),
                ),
              OutlinedButton.icon(
                icon: const Icon(Icons.image_search),
                label: const Text('Objets semblables'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: Text('Semblables à ${eventTitle(e)}')),
                      body: EventGrid(
                        server: server,
                        load: (before) => before == null
                            ? searchEvents(serverId: server.id, similarTo: e.id, limit: 50)
                            : Future.value(<EventView>[]),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Exports Frigate : lecture du MP4, renommage, suppression.
class ExportsScreen extends StatefulWidget {
  const ExportsScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<ExportsScreen> createState() => _ExportsScreenState();
}

class _ExportsScreenState extends State<ExportsScreen> {
  late Future<List<ExportView>> _exports = listExports(serverId: widget.server.id);

  void _reload() => setState(() => _exports = listExports(serverId: widget.server.id));

  Future<void> _rename(ExportView x) async {
    final name = TextEditingController(text: x.name);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Renommer l\'export'),
        content: TextField(controller: name, autofocus: true, maxLength: 256),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Renommer')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (await runAction(
      context,
      () => renameExport(serverId: widget.server.id, id: x.id, name: name.text),
      'Export renommé',
    )) {
      _reload();
    }
  }

  Future<void> _delete(ExportView x) async {
    if (!await confirmAction(
      context,
      'Supprimer cet export ?',
      'La vidéo sera effacée de Frigate.',
      action: 'Supprimer',
    )) {
      return;
    }
    if (!mounted) return;
    if (await runAction(context, () => deleteExports(serverId: widget.server.id, ids: [x.id]), 'Export supprimé')) {
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Exports')),
      body: RefreshIndicator(
        onRefresh: () async => _reload(),
        child: FutureBuilder(
          future: _exports,
          builder: (context, snap) {
            if (snap.hasError) {
              return ListView(
                children: [Padding(padding: const EdgeInsets.all(24), child: Text(describeError(snap.error!)))],
              );
            }
            final list = snap.data;
            if (list == null) return const Center(child: CircularProgressIndicator());
            if (list.isEmpty) {
              return ListView(
                children: const [Padding(padding: EdgeInsets.all(24), child: Text('Aucun export.'))],
              );
            }
            return ListView(
              children: [
                for (final x in list)
                  ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 96,
                        height: 54,
                        child: x.thumbUrl == null
                            ? ColoredBox(color: colors.surfaceContainerHighest)
                            : Image.network(
                                x.thumbUrl!,
                                fit: BoxFit.cover,
                                cacheWidth: 192,
                                errorBuilder: (_, _, _) => ColoredBox(color: colors.surfaceContainerHighest),
                              ),
                      ),
                    ),
                    title: Text(x.name.isEmpty ? x.camera : x.name),
                    subtitle: Text(
                      [
                        x.camera,
                        if (x.date != null)
                          '${dayLabel(localTime(x.date!), DateTime.now())} ${hourMinute(localTime(x.date!))}',
                        if (x.inProgress) 'en cours',
                      ].join(' · '),
                    ),
                    enabled: !x.inProgress && x.videoUrl != null,
                    trailing: x.inProgress
                        ? null
                        : PopupMenuButton<int>(
                            tooltip: 'Plus',
                            onSelected: (i) => i == 0 ? _rename(x) : _delete(x),
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: 0,
                                child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Renommer')),
                              ),
                              PopupMenuItem(
                                value: 1,
                                child: ListTile(leading: Icon(Icons.delete_outline), title: Text('Supprimer')),
                              ),
                            ],
                          ),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => VodScreen(
                          title: x.name.isEmpty ? x.camera : x.name,
                          subtitle: x.camera,
                          url: x.videoUrl!,
                          hls: false,
                        ),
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
