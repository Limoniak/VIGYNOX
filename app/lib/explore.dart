import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'tv.dart';
import 'actions.dart';
import 'chat.dart';
import 'classification.dart';
import 'faces.dart';
import 'player.dart';
import 'review.dart';
import 'servers.dart' show camLabel, rememberLabels, EmptyList, NoServer;
import 'src/rust/api/admin.dart';
import 'src/rust/api/browse.dart';
import 'src/rust/api/control.dart';
import 'src/rust/api/core.dart';
import 'src/rust/api/motion.dart' show recordingFrameUrl;
import 'ui.dart';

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
  // Fin du jour choisi (secondes Unix) : la liste commence là.
  DateTime? _day;
  List<CameraView> _cameras = [];
  int _generation = 0;
  final _search = TextEditingController();

  bool get _filtered => _camera != null || _label != null || _query.isNotEmpty || _day != null;

  void _clearFilters() => _set(() {
    _camera = _label = null;
    _query = '';
    _search.clear();
    _day = null;
  });

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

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
      _search.clear();
      _day = null;
      _loadCameras();
    }
  }

  void _loadCameras() {
    final s = widget.server;
    _cameras = [];
    if (s == null) return;
    listCameras(serverId: s.id).then(rememberLabels).then((c) {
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
                  builder: (_) => switch (i) {
                    0 => FaceLibraryScreen(server: server),
                    1 => ClassificationScreen(server: server),
                    _ => ChatScreen(server: server),
                  },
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
                PopupMenuItem(
                  value: 2,
                  child: ListTile(leading: Icon(Icons.forum_outlined), title: Text('Chat IA')),
                ),
              ],
            ),
        ],
      ),
      body: server == null
          ? const NoServer()
          : LayoutBuilder(
              builder: (context, box) => Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: SearchBar(
                      controller: _search,
                      hintText: 'Rechercher (ex. « voiture rouge »)',
                      leading: const Icon(Icons.search),
                      onSubmitted: (q) => _set(() => _query = q.trim()),
                      trailing: [
                        if (_query.isNotEmpty)
                          IconButton(
                            tooltip: 'Effacer la recherche',
                            icon: const Icon(Icons.close),
                            onPressed: () => _set(() {
                              _query = '';
                              _search.clear();
                            }),
                          ),
                      ],
                    ),
                  ),
                  if (_query.isEmpty && box.maxHeight > 200) // clavier ouvert à l'horizontale : place aux résultats
                    SizedBox(
                      height: rowHeight(context, 48),
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: _day == null
                                ? ActionChip(
                                    avatar: const Icon(Icons.calendar_today_outlined, size: 18),
                                    label: const Text('Date'),
                                    onPressed: _pickDay,
                                  )
                                : InputChip(
                                    avatar: const Icon(Icons.calendar_today, size: 18),
                                    label: Text(
                                      'Jusqu\'au ${MaterialLocalizations.of(context).formatShortDate(_day!)}',
                                    ),
                                    selected: true,
                                    onPressed: _pickDay,
                                    deleteButtonTooltipMessage: 'Retirer la date',
                                    onDeleted: () => _set(() => _day = null),
                                  ),
                          ),
                          _chip('Toutes les caméras', _camera == null, () => _set(() => _camera = null)),
                          for (final c in _cameras)
                            _chip(c.label, _camera == c.name, () => _set(() => _camera = c.name)),
                        ],
                      ),
                    ),
                  if (_query.isEmpty && box.maxHeight > 200 && labels.isNotEmpty)
                    SizedBox(
                      height: rowHeight(context, 48),
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        children: [
                          _chip('Tous les objets', _label == null, () => _set(() => _label = null)),
                          for (final l in labels) _chip(labelName(label: l), _label == l, () => _set(() => _label = l)),
                        ],
                      ),
                    ),
                  Expanded(
                    child: EventGrid(
                      key: ValueKey('${server.id}/$_generation'),
                      server: server,
                      onClearFilters: _filtered ? _clearFilters : null,
                      load: (before) => _query.isNotEmpty
                          ? (before == null
                                ? searchEvents(serverId: server.id, query: _query, limit: 50)
                                : Future.value(<EventView>[])) // la recherche n'est pas paginée
                          : listEvents(
                              serverId: server.id,
                              camera: _camera,
                              label: _label,
                              before: before ?? _until,
                              limit: 50,
                            ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  /// Minuit local à la fin du jour choisi.
  double? get _until {
    final d = _day;
    return d == null ? null : DateTime(d.year, d.month, d.day + 1).millisecondsSinceEpoch / 1000;
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final day = await pickDate(
      context: context,
      initialDate: _day ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
      helpText: 'Objets jusqu\'au',
    );
    if (day != null && mounted) _set(() => _day = day);
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: ChoiceChip(label: Text(label), selected: selected, onSelected: (_) => onTap()),
  );
}

/// Grille d'objets suivis chargée page par page. `load(before)` : page plus ancienne que `before`.
class EventGrid extends StatefulWidget {
  const EventGrid({super.key, required this.server, required this.load, this.onClearFilters});
  final ServerView server;

  /// Filtres actifs : la liste vide le dit et propose de les effacer.
  final VoidCallback? onClearFilters;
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
      footer = ErrorView(_error!, server: widget.server, onRetry: _more);
    } else if (_loading) {
      footer = const Loading();
    } else if (_items.isEmpty) {
      footer = EmptyList(
        widget.onClearFilters == null ? 'Aucun objet suivi pour le moment.' : 'Aucun objet avec ces filtres.',
        onClear: widget.onClearFilters,
      );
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
    return FocusRing(
      radius: 12,
      child: Card(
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
                      '${camLabel(e.camera)} · ${dayLabel(start, DateTime.now())} ${hourMinute(start)}',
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
      ),
    );
  }
}

/// Un objet suivi : capture, score, zones, description GenAI, clip, objets semblables.
class EventScreen extends StatefulWidget {
  const EventScreen({super.key, required this.server, required this.event});
  final ServerView server;
  final EventView event;

  @override
  State<EventScreen> createState() => _EventScreenState();
}

class _EventScreenState extends State<EventScreen> {
  late String? _description = widget.event.description;
  late String? _subLabel = widget.event.subLabel;
  late final Future<List<TimelineStep>> _timeline = eventTimeline(serverId: server.id, eventId: widget.event.id);

  ServerView get server => widget.server;

  Future<void> _editDescription() async {
    final d = await editText(context, 'Description', _description ?? '', maxLines: 8, maxLength: 10000);
    if (d == null || !mounted) return;
    final id = widget.event.id;
    if (await runAction(
      context,
      () => setDescription(serverId: server.id, eventId: id, description: d),
      'Description enregistrée',
    )) {
      setState(() => _description = d.isEmpty ? null : d);
    }
  }

  Future<void> _regenerate(bool fromSnapshot) => runAction(
    context,
    () => regenerateDescription(serverId: server.id, eventId: widget.event.id, fromSnapshot: fromSnapshot),
    'Nouvelle description demandée : rouvrez l\'objet dans quelques instants',
  );

  Future<void> _editSubLabel() async {
    final s = await editText(
      context,
      'Sous-libellé',
      _subLabel ?? '',
      label: 'Nom, plaque… (vide : effacer)',
      maxLength: 100,
    );
    if (s == null || !mounted) return;
    if (await runAction(
      context,
      () => setSubLabel(serverId: server.id, eventId: widget.event.id, subLabel: s),
      'Sous-libellé enregistré',
    )) {
      setState(() => _subLabel = s.isEmpty ? null : s);
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final name = labelName(label: e.label);
    final title = _subLabel == null ? name : '$name ($_subLabel)';
    final text = Theme.of(context).textTheme;
    final start = localTime(e.startTime);
    final end = e.endTime;
    final when = '${camLabel(e.camera)} · ${dayLabel(start, DateTime.now())} ${hourMinute(start)}';
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          mediaMenu([
            if (e.hasSnapshot)
              (
                what: 'la capture',
                url: mediaFileUrl(serverId: server.id, kind: 'snapshot', id: e.id),
                name: '${e.camera}-${e.id}.jpg',
                mime: 'image/jpeg',
              ),
            if (e.hasClip)
              (
                what: 'le clip',
                url: mediaFileUrl(serverId: server.id, kind: 'clip', id: e.id),
                name: '${e.camera}-${e.id}.mp4',
                mime: 'video/mp4',
              ),
          ]),
          IconButton(
            tooltip: 'Changer le sous-libellé',
            icon: const Icon(Icons.edit_outlined),
            onPressed: _editSubLabel,
          ),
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
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            FitImage(
              child: ClipRRect(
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
            ),
            const SizedBox(height: 16),
            Text(when, style: text.titleMedium),
            if (end != null) Text('Durée : ${durationLabel(end - e.startTime)}'),
            if (eventMeta(e).isNotEmpty) Text(eventMeta(e)),
            const SizedBox(height: 12),
            Card.outlined(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Description IA', style: text.titleSmall),
                    const SizedBox(height: 4),
                    SelectableText(_description ?? 'Aucune description.'),
                    OverflowBar(
                      alignment: MainAxisAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: _editDescription,
                          icon: const Icon(Icons.edit_outlined),
                          label: const Text('Modifier'),
                        ),
                        PopupMenuButton<bool>(
                          tooltip: 'Régénérer',
                          onSelected: _regenerate,
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: false, child: Text('Depuis les miniatures')),
                            PopupMenuItem(value: true, child: Text('Depuis la capture')),
                          ],
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [Icon(Icons.auto_awesome, size: 18), SizedBox(width: 6), Text('Régénérer')],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            _steps(e),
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
                          title: title,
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
                if (e.hasClip)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.movie_creation_outlined),
                    label: const Text('Exporter'),
                    onPressed: () => exportRange(
                      context,
                      server,
                      e.camera,
                      e.startTime - clipPadding,
                      (e.endTime ?? DateTime.now().millisecondsSinceEpoch / 1000) + clipPadding,
                    ),
                  ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.image_search),
                  label: const Text('Objets semblables'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: Text('Semblables à $title')),
                        body: SafeArea(
                          top: false,
                          child: EventGrid(
                            server: server,
                            load: (before) => before == null
                                ? searchEvents(serverId: server.id, similarTo: e.id, limit: 50)
                                : Future.value(<EventView>[]),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Parcours de l'objet : chaque étape avec l'image enregistrée à cet instant.
  Widget _steps(EventView e) => FutureBuilder(
    future: _timeline,
    builder: (context, snap) {
      final steps = snap.data;
      if (steps == null || steps.isEmpty) return const SizedBox.shrink(); // erreur ou rien : pas de carte
      String clock(double t) {
        final d = DateTime.fromMillisecondsSinceEpoch((t * 1000).round());
        return '${hourMinute(d)}:${d.second.toString().padLeft(2, '0')}';
      }

      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Card.outlined(
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Text('Parcours', style: Theme.of(context).textTheme.titleSmall),
              ),
              for (final st in steps)
                ListTile(
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 64,
                      height: 36,
                      child: Image.network(
                        recordingFrameUrl(serverId: server.id, camera: e.camera, time: st.time, height: 180),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Icon(_stepIcon(st.kind)),
                      ),
                    ),
                  ),
                  title: Text(st.text),
                  subtitle: Text('${clock(st.time)} · +${durationLabel(st.time - steps.first.time)}'),
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (_) => Dialog(
                      clipBehavior: Clip.antiAlias,
                      child: InteractiveViewer(
                        maxScale: 5,
                        child: Image.network(
                          recordingFrameUrl(serverId: server.id, camera: e.camera, time: st.time, height: 720),
                          errorBuilder: (_, _, _) => const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('Image indisponible (pas d\'enregistrement à cet instant).'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Exports Frigate : lecture du MP4, renommage, suppression, dossiers.
class ExportsScreen extends StatefulWidget {
  const ExportsScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<ExportsScreen> createState() => _ExportsScreenState();
}

class _ExportsScreenState extends State<ExportsScreen> {
  late Future<List<ExportView>> _exports = _loadExports();
  Timer? _poll;
  // Dossiers : une erreur (Frigate sans dossiers) laisse la liste vide.
  late Future<List<ExportCaseView>> _cases = _loadCases();

  /// Filtre : null = tous, '' = hors dossier, sinon identifiant du dossier.
  String? _case;

  Future<List<ExportCaseView>> _loadCases() =>
      listExportCases(serverId: widget.server.id).catchError((_) => <ExportCaseView>[]);

  /// Tant qu'un export est en cours, la liste se relit toutes les 5 s.
  Future<List<ExportView>> _loadExports() {
    final f = listExports(serverId: widget.server.id);
    f.then((list) {
      _poll?.cancel();
      if (mounted && list.any((x) => x.inProgress)) _poll = Timer(const Duration(seconds: 5), _reload);
    }, onError: (_) {});
    return f;
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _exports = _loadExports();
      _cases = _loadCases();
    });
  }

  Future<void> _newCase() async {
    final name = await editText(context, 'Nouveau dossier', '', label: 'Nom', maxLength: 100, action: 'Créer');
    if (name == null || name.isEmpty || !mounted) return;
    if (await runAction(
      context,
      () => createExportCase(serverId: widget.server.id, name: name, description: ''),
      'Dossier créé',
    )) {
      _reload();
    }
  }

  Future<void> _caseMenu(ExportCaseView c) async {
    final act = await pickAction(context, c.name, const [
      (0, Icons.edit_outlined, 'Renommer'),
      (1, Icons.folder_off_outlined, 'Supprimer le dossier, garder les exports'),
      (2, Icons.delete_outline, 'Supprimer le dossier et ses exports'),
    ], subtitle: c.description);
    if (act == null || !mounted) return;
    final id = widget.server.id;
    if (act == 0) {
      final name = await editText(context, 'Renommer le dossier', c.name, maxLength: 100);
      if (name == null || name.isEmpty || !mounted) return;
      if (await runAction(
        context,
        () => updateExportCase(serverId: id, id: c.id, name: name, description: c.description ?? ''),
        'Dossier renommé',
      )) {
        _reload();
      }
      return;
    }
    final withExports = act == 2;
    if (!await confirmAction(
      context,
      'Supprimer « ${c.name} » ?',
      withExports ? 'Le dossier et toutes ses vidéos seront effacés de Frigate.' : 'Les exports restent, hors dossier.',
      action: 'Supprimer',
    )) {
      return;
    }
    if (!mounted) return;
    if (await runAction(
      context,
      () => deleteExportCase(serverId: id, id: c.id, deleteExports: withExports),
      'Dossier supprimé',
    )) {
      if (_case == c.id) _case = null;
      _reload();
    }
  }

  Future<void> _move(ExportView x) async {
    final cases = await _cases;
    if (!mounted) return;
    // '' : hors dossier.
    final target = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Ranger dans…')),
            ListTile(
              leading: const Icon(Icons.folder_off_outlined),
              title: const Text('Hors dossier'),
              selected: x.caseId == null,
              onTap: () => Navigator.pop(context, ''),
            ),
            for (final c in cases)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(c.name),
                selected: x.caseId == c.id,
                onTap: () => Navigator.pop(context, c.id),
              ),
          ],
        ),
      ),
    );
    if (target == null || target == (x.caseId ?? '') || !mounted) return;
    if (await runAction(
      context,
      () => moveExports(serverId: widget.server.id, ids: [x.id], caseId: target.isEmpty ? null : target),
      'Export rangé',
    )) {
      _reload();
    }
  }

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
      appBar: AppBar(
        title: const Text('Exports'),
        actions: [
          IconButton(
            tooltip: 'Nouveau dossier',
            icon: const Icon(Icons.create_new_folder_outlined),
            onPressed: _newCase,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: () async => _reload(),
          child: FutureBuilder(
            future: Future.wait([_exports, _cases]),
            builder: (context, snap) {
              if (snap.hasError) {
                return ErrorView(snap.error!, server: widget.server, onRetry: _reload);
              }
              final data = snap.data;
              if (data == null) return const Loading();
              final cases = data[1] as List<ExportCaseView>;
              final list = [
                for (final x in data[0] as List<ExportView>)
                  if (_case == null || (x.caseId ?? '') == _case) x,
              ];
              return ListView(
                children: [
                  if (cases.isNotEmpty)
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      child: Row(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('Tous'),
                            selected: _case == null,
                            onSelected: (_) => setState(() => _case = null),
                          ),
                          ChoiceChip(
                            label: const Text('Hors dossier'),
                            selected: _case == '',
                            onSelected: (_) => setState(() => _case = ''),
                          ),
                          for (final c in cases)
                            GestureDetector(
                              onLongPress: () => _caseMenu(c),
                              child: ChoiceChip(
                                avatar: const Icon(Icons.folder_outlined, size: 18),
                                label: Text(c.name),
                                selected: _case == c.id,
                                onSelected: (_) => setState(() => _case = c.id),
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (cases.isNotEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        'Appui long sur un dossier pour le renommer ou le supprimer.',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Aucun export.')),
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
                              onSelected: (i) => switch (i) {
                                0 => _rename(x),
                                2 => _move(x),
                                3 => shareMedia(
                                  context,
                                  x.videoUrl!,
                                  '${x.name.isEmpty ? x.camera : x.name}.mp4',
                                  'video/mp4',
                                ),
                                4 => shareMedia(
                                  context,
                                  x.videoUrl!,
                                  '${x.name.isEmpty ? x.camera : x.name}.mp4',
                                  'video/mp4',
                                  save: true,
                                ),
                                _ => _delete(x),
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  value: 0,
                                  child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Renommer')),
                                ),
                                if (x.videoUrl != null)
                                  const PopupMenuItem(
                                    value: 3,
                                    child: ListTile(leading: Icon(Icons.share_outlined), title: Text('Partager')),
                                  ),
                                if (x.videoUrl != null)
                                  const PopupMenuItem(
                                    value: 4,
                                    child: ListTile(
                                      leading: Icon(Icons.download_outlined),
                                      title: Text('Enregistrer dans la galerie'),
                                    ),
                                  ),
                                PopupMenuItem(
                                  value: 2,
                                  child: ListTile(
                                    leading: Icon(Icons.drive_file_move_outlined),
                                    title: Text('Ranger dans un dossier'),
                                  ),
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
      ),
    );
  }
}

IconData _stepIcon(String kind) => switch (kind) {
  'visible' => Icons.visibility_outlined,
  'entered_zone' => Icons.location_on_outlined,
  'active' => Icons.directions_walk,
  'stationary' => Icons.pause_circle_outline,
  'attribute' => Icons.badge_outlined,
  'gone' => Icons.logout,
  'heard' => Icons.hearing,
  _ => Icons.circle_outlined,
};
