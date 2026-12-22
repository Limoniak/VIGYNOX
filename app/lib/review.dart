import 'package:material_ui/material_ui.dart';

import 'tv.dart';
import 'actions.dart';
import 'motion.dart';
import 'player.dart';
import 'stats.dart';
import 'servers.dart' show camLabel, describeError, rememberLabels, EmptyList, NoServer;
import 'src/rust/api/alerts.dart' show markFalseAlarm;
import 'src/rust/api/browse.dart';
import 'src/rust/api/control.dart';
import 'src/rust/api/core.dart';
import 'ui.dart';

/// Incrémenté quand des reviews sont marquées vues ou non vues, ou supprimées : le badge se relit.
final reviewsChanged = ValueNotifier(0);

const _months = ['janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'];
const _weekdays = ['lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche'];

DateTime localTime(double ts) => DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());

/// En-tête de jour : « Aujourd'hui », « Hier », « lundi 14 déc. » (année si autre que l'actuelle).
String dayLabel(DateTime d, DateTime now) {
  final day = DateTime(d.year, d.month, d.day);
  final diff = DateTime(now.year, now.month, now.day).difference(day).inDays;
  if (diff == 0) return 'Aujourd\'hui';
  if (diff == 1) return 'Hier';
  final year = d.year == now.year ? '' : ' ${d.year}';
  return '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}$year';
}

/// Nombre à une décimale, à la française : « 1,5 ».
String decimal(double v) => v.toStringAsFixed(1).replaceAll('.', ',');

String hourMinute(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// « 45 s », « 3 min 05 », « 1 h 02 ».
String durationLabel(double seconds) {
  final s = seconds.round();
  if (s < 60) return '$s s';
  if (s < 3600) return '${s ~/ 60} min ${(s % 60).toString().padLeft(2, '0')}';
  return '${s ~/ 3600} h ${(s % 3600 ~/ 60).toString().padLeft(2, '0')}';
}

/// Historique des alertes et détections, les plus récentes d'abord, chargé page par page.
class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key, required this.server, required this.title});
  final ServerView? server;
  final Widget title;

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  static const _page = 50;
  final _scroll = ScrollController();
  SeverityDto _severity = SeverityDto.alert;
  String? _camera;
  String? _label;
  String? _zone;
  bool _unreviewed = false;
  DateTime? _day; // jour affiché, sinon tout l'historique
  List<CameraView> _cameras = [];
  final _items = <ReviewView>[];
  final _reviewed = <String, bool>{}; // changements faits depuis l'app (ReviewView est immuable)
  bool _loading = false;
  bool _done = false;
  Object? _error;
  int _generation = 0; // ignore les réponses d'un filtre ou d'un serveur précédent

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 800) _more();
    });
    _reset();
  }

  @override
  void didUpdateWidget(ReviewScreen old) {
    super.didUpdateWidget(old);
    if (widget.server?.id != old.server?.id) {
      _camera = _label = _zone = null;
      _reset();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _reset() async {
    _generation++;
    setState(() {
      _items.clear();
      _selected.clear(); // ids de l'ancienne liste, voire d'un autre serveur
      _loading = false;
      _done = widget.server == null;
      _error = null;
    });
    final server = widget.server;
    if (server == null) return;
    final gen = _generation;
    listCameras(serverId: server.id).then(rememberLabels).then((c) {
      if (mounted && gen == _generation) setState(() => _cameras = c);
    }, onError: (_) {}); // le filtre reste vide, la liste affiche déjà l'erreur
    await _more();
  }

  Future<void> _more() async {
    final server = widget.server;
    if (_loading || _done || server == null) return;
    final gen = _generation;
    setState(() => _loading = true);
    try {
      final day = _day;
      final dayEnd = day == null ? null : DateTime(day.year, day.month, day.day + 1);
      final page = await listReviews(
        serverId: server.id,
        severity: _severity,
        camera: _camera,
        label: _label,
        zone: _zone,
        unreviewed: _unreviewed,
        after: day == null ? null : day.millisecondsSinceEpoch / 1000,
        before: _items.lastOrNull?.startTime ?? (dayEnd == null ? null : dayEnd.millisecondsSinceEpoch / 1000),
        limit: _page,
      );
      if (!mounted || gen != _generation) return;
      setState(() {
        _items.addAll(page);
        _done = page.length < _page;
        _error = null;
      });
    } catch (e) {
      if (mounted && gen == _generation) setState(() => _error = e);
    } finally {
      if (mounted && gen == _generation) setState(() => _loading = false);
    }
  }

  bool _isReviewed(ReviewView r) => _reviewed[r.id] ?? r.reviewed;

  /// Sélection multiple (appui long) : actions groupées dans la barre du haut.
  final Set<String> _selected = {};

  void _toggleSelected(ReviewView r) =>
      setState(() => _selected.contains(r.id) ? _selected.remove(r.id) : _selected.add(r.id));

  Future<void> _setReviewed(ServerView server, List<String> ids, bool reviewed) async {
    final ok = await runAction(
      context,
      () => setReviewed(serverId: server.id, ids: ids, reviewed: reviewed),
      ids.length == 1
          ? (reviewed ? 'Marquée comme vue' : 'Marquée comme non vue')
          : '${ids.length} marquées comme ${reviewed ? 'vues' : 'non vues'}',
    );
    if (ok && mounted) {
      setState(() {
        _reviewed.addAll({for (final id in ids) id: reviewed});
        _selected.clear();
      });
      reviewsChanged.value++;
    }
  }

  Future<void> _deleteSelected(ServerView server) async {
    final ids = _selected.toList();
    if (!await confirmAction(
      context,
      'Supprimer ${ids.length} review${ids.length > 1 ? 's' : ''} ?',
      'Les reviews et leurs médias seront effacés de Frigate.',
      action: 'Supprimer',
    )) {
      return;
    }
    if (!mounted) return;
    if (await runAction(context, () => deleteReviews(serverId: server.id, ids: ids), 'Supprimé')) {
      setState(() {
        _items.removeWhere((r) => ids.contains(r.id));
        _selected.clear();
      });
      reviewsChanged.value++;
    }
  }

  AppBar _selectionBar(ServerView server) {
    final ids = _selected.toList();
    return AppBar(
      leading: IconButton(
        tooltip: 'Annuler la sélection',
        icon: const Icon(Icons.close),
        onPressed: () => setState(_selected.clear),
      ),
      title: Text('${ids.length} sélectionnée${ids.length > 1 ? 's' : ''}'),
      actions: [
        IconButton(
          tooltip: 'Tout sélectionner',
          icon: const Icon(Icons.select_all),
          onPressed: () => setState(() => _selected.addAll(_items.map((r) => r.id))),
        ),
        IconButton(
          tooltip: 'Marquer comme vues',
          icon: const Icon(Icons.done),
          onPressed: () => _setReviewed(server, ids, true),
        ),
        IconButton(
          tooltip: 'Marquer comme non vues',
          icon: const Icon(Icons.mark_email_unread_outlined),
          onPressed: () => _setReviewed(server, ids, false),
        ),
        IconButton(
          tooltip: 'Supprimer',
          icon: const Icon(Icons.delete_outline),
          onPressed: () => _deleteSelected(server),
        ),
      ],
    );
  }

  /// Lecteur d'une review de la liste, avec « suivante » (la plus ancienne d'après, au moment du toucher).
  Widget _clip(ServerView server, ReviewView r) {
    final at = _items.indexWhere((x) => x.id == r.id);
    return ClipPlayerScreen(
      server: server,
      review: r,
      reviewed: _isReviewed(r),
      onChanged: ({reviewed, deleted = false}) => _changed(r, reviewed: reviewed, deleted: deleted),
      next: () {
        final i = _items.indexWhere((x) => x.id == r.id);
        // Review supprimée entre-temps : la suivante a pris sa place.
        final n = i < 0 ? at : i + 1;
        return n >= 0 && n < _items.length ? _clip(server, _items[n]) : null;
      },
    );
  }

  void _changed(ReviewView r, {bool? reviewed, bool deleted = false}) {
    if (!mounted) return;
    setState(() {
      if (deleted) _items.remove(r);
      if (reviewed != null) _reviewed[r.id] = reviewed;
    });
    reviewsChanged.value++;
  }

  Future<void> _markAllReviewed(ServerView server) async {
    final ids = [
      for (final r in _items)
        if (!_isReviewed(r)) r.id,
    ];
    if (ids.isNotEmpty) await _setReviewed(server, ids, true);
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    return PopScope(
      canPop: _selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_selected.clear); // retour : quitte d'abord la sélection
      },
      child: Scaffold(
        appBar: server != null && _selected.isNotEmpty
            ? _selectionBar(server)
            : AppBar(
                title: widget.title,
                actions: [
                  if (server != null)
                    IconButton(
                      tooltip: 'Mouvement',
                      icon: const Icon(Icons.timeline),
                      onPressed: () =>
                          Navigator.of(context).push(MaterialPageRoute(builder: (_) => MotionScreen(server: server))),
                    ),
                  if (server != null)
                    IconButton(
                      tooltip: 'Statistiques',
                      icon: const Icon(Icons.bar_chart),
                      onPressed: () =>
                          Navigator.of(context).push(MaterialPageRoute(builder: (_) => StatsScreen(server: server))),
                    ),
                  if (server != null && _items.isNotEmpty)
                    IconButton(
                      tooltip: 'Tout marquer comme vu',
                      icon: const Icon(Icons.done_all),
                      onPressed: () => _markAllReviewed(server),
                    ),
                ],
                bottom: server == null
                    ? null
                    : PreferredSize(
                        preferredSize: Size.fromHeight(rowHeight(context, 48) + rowHeight(context, 56)),
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16),
                              child: SizedBox(
                                width: double.infinity,
                                child: SegmentedButton<SeverityDto>(
                                  showSelectedIcon: false,
                                  segments: const [
                                    ButtonSegment(value: SeverityDto.alert, label: FitText('Alertes')),
                                    ButtonSegment(value: SeverityDto.detection, label: FitText('Détections')),
                                  ],
                                  selected: {_severity},
                                  onSelectionChanged: (s) {
                                    _severity = s.first;
                                    _reset();
                                  },
                                ),
                              ),
                            ),
                            SizedBox(height: rowHeight(context, 56), child: _filters()),
                          ],
                        ),
                      ),
              ),
        body: server == null ? const NoServer() : RefreshIndicator(onRefresh: _reset, child: _list(server)),
      ),
    );
  }

  Widget _filters() {
    final cams = _camera == null ? _cameras : _cameras.where((c) => c.name == _camera);
    final labels = {for (final c in cams) ...c.labels}.toList()..sort();
    final zones = {for (final c in cams) ...c.zones}.toList()..sort();
    final day = _day;
    return ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      children: [
        _menu('Caméra', Icons.videocam_outlined, _camera, [for (final c in _cameras) c.name], (v) {
          _camera = v;
          _zone = null; // les zones dépendent de la caméra
        }, show: camLabel),
        _menu('Objet', Icons.category_outlined, _label, labels, (v) => _label = v, show: (l) => labelName(label: l)),
        if (zones.isNotEmpty || _zone != null) _menu('Zone', Icons.crop_free, _zone, zones, (v) => _zone = v),
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: InputChip(
            avatar: const Icon(Icons.calendar_today, size: 18),
            label: Text(day == null ? 'Date' : dayLabel(day, DateTime.now())),
            selected: day != null,
            showCheckmark: false,
            onPressed: _pickDay,
            onDeleted: day == null
                ? null
                : () {
                    _day = null;
                    _reset();
                  },
          ),
        ),
        FilterChip(
          label: const Text('Non vues'),
          selected: _unreviewed,
          onSelected: (v) {
            _unreviewed = v;
            _reset();
          },
        ),
      ],
    );
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final picked = await pickDate(
      context: context,
      initialDate: _day ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: now,
    );
    if (picked == null) return;
    _day = picked;
    _reset();
  }

  /// Puce à menu : « Tous » efface le filtre.
  Widget _menu(
    String name,
    IconData icon,
    String? value,
    List<String> options,
    void Function(String?) set, {
    String Function(String) show = _same,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: PopupMenuButton<String>(
        tooltip: 'Filtrer : $name',
        onSelected: (v) {
          set(v.isEmpty ? null : v);
          _reset();
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: '', child: Text('$name : tous')),
          for (final o in options) PopupMenuItem(value: o, child: Text(show(o))),
        ],
        child: Chip(
          avatar: Icon(icon, size: 18),
          label: Text(value == null ? name : show(value)),
          backgroundColor: value == null ? null : Theme.of(context).colorScheme.secondaryContainer,
        ),
      ),
    );
  }

  Widget _list(ServerView server) {
    final now = DateTime.now();
    final rows = <Widget>[];
    String? lastDay;
    for (final r in _items) {
      final day = dayLabel(localTime(r.startTime), now);
      if (day != lastDay) {
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
            child: Text(day, style: Theme.of(context).textTheme.titleSmall),
          ),
        );
        lastDay = day;
      }
      final reviewed = _isReviewed(r);
      rows.add(
        // Glisser vers la droite : vue / non vue, sans ouvrir le clip.
        Dismissible(
          key: ValueKey(r.id),
          direction: _selected.isEmpty ? DismissDirection.startToEnd : DismissDirection.none,
          confirmDismiss: (_) async {
            await _setReviewed(server, [r.id], !reviewed);
            return false; // la carte reste dans la liste
          },
          background: Container(
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.only(left: 24),
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Row(
              children: [
                Icon(reviewed ? Icons.mark_email_unread_outlined : Icons.done),
                const SizedBox(width: 8),
                Text(reviewed ? 'Non vue' : 'Vue'),
              ],
            ),
          ),
          child: _ReviewCard(
            review: r,
            reviewed: reviewed,
            selected: _selected.contains(r.id),
            selecting: _selected.isNotEmpty,
            onSelect: () => _toggleSelected(r),
            onOpen: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => _clip(server, r))),
          ),
        ),
      );
    }
    final Widget footer;
    if (_error != null) {
      footer = ErrorView(_error!, server: widget.server, onRetry: _more);
    } else if (_loading) {
      footer = const Loading();
    } else if (_items.isEmpty) {
      final filtered = _camera != null || _label != null || _zone != null || _unreviewed || _day != null;
      footer = EmptyList(
        filtered
            ? 'Aucune review avec ces filtres.'
            : _severity == SeverityDto.alert
            ? 'Aucune alerte pour le moment.'
            : 'Aucune détection pour le moment.',
        onClear: filtered
            ? () {
                _camera = _label = _zone = null;
                _unreviewed = false;
                _day = null;
                _reset();
              }
            : null,
      );
    } else {
      footer = const SizedBox.shrink();
    }
    return ListView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(), // tirer pour rafraîchir même si vide
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
      children: [
        ...rows,
        Padding(padding: const EdgeInsets.all(24), child: footer),
      ],
    );
  }
}

/// Prévient la liste d'un changement fait dans l'écran du clip.
typedef ReviewChanged = void Function({bool? reviewed, bool deleted});

class _ReviewCard extends StatelessWidget {
  const _ReviewCard({
    required this.review,
    required this.reviewed,
    required this.onOpen,
    this.selected = false,
    this.selecting = false,
    this.onSelect,
  });
  final ReviewView review;
  final bool reviewed;
  final VoidCallback onOpen;
  final bool selected;

  /// Une sélection est en cours : un toucher sélectionne au lieu d'ouvrir.
  final bool selecting;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final r = review;
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final start = localTime(r.startTime);
    final end = r.endTime;
    final meta = [r.camera, hourMinute(start), if (end != null) durationLabel(end - r.startTime)].join(' · ');
    final title = r.title ?? (r.labels.isEmpty ? 'Activité' : r.labels.map((l) => labelName(label: l)).join(', '));
    final thumb = r.thumbUrl;
    return FocusRing(
      radius: 12,
      child: Card(
        margin: const EdgeInsets.only(bottom: 8),
        clipBehavior: Clip.antiAlias,
        color: selected ? colors.secondaryContainer : null,
        child: InkWell(
          onLongPress: onSelect,
          onTap: selecting ? onSelect : onOpen,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: SizedBox(
                    width: 128,
                    height: 72,
                    child: thumb == null
                        ? ColoredBox(color: colors.surfaceContainerHighest)
                        : Image.network(
                            thumb,
                            fit: BoxFit.cover,
                            cacheWidth: 256, // miniature : pas besoin de la pleine résolution en mémoire
                            errorBuilder: (_, _, _) => ColoredBox(color: colors.surfaceContainerHighest),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: reviewed ? text.titleSmall?.copyWith(color: colors.onSurfaceVariant) : text.titleSmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(meta, style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                      if (r.summary != null) ...[
                        const SizedBox(height: 4),
                        Text(r.summary!, style: text.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                      ],
                      if (end == null || (r.threatLevel ?? 0) > 0) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          children: [
                            if (end == null) _Tag('En cours', colors.primaryContainer, colors.onPrimaryContainer),
                            if (r.threatLevel == 1)
                              _Tag('Suspect', colors.tertiaryContainer, colors.onTertiaryContainer),
                            if ((r.threatLevel ?? 0) >= 2)
                              _Tag('Menace', colors.errorContainer, colors.onErrorContainer),
                          ],
                        ),
                      ],
                    ],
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

class _Tag extends StatelessWidget {
  const _Tag(this.label, this.background, this.foreground);
  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(100)),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: Text(label, style: TextStyle(color: foreground, fontSize: 12)),
    ),
  );
}

/// Clip d'une review (HLS des enregistrements Frigate), avec son résumé et ses objets suivis.
class ClipPlayerScreen extends StatefulWidget {
  const ClipPlayerScreen({
    super.key,
    required this.server,
    required this.review,
    this.reviewed,
    this.onChanged,
    this.next,
  });
  final ServerView server;
  final ReviewView review;

  /// Écran de la review suivante de la liste (null : c'était la dernière chargée).
  final Widget? Function()? next;

  /// État « vue » connu de la liste ; sinon celui de la review.
  final bool? reviewed;
  final ReviewChanged? onChanged;

  @override
  State<ClipPlayerScreen> createState() => _ClipPlayerScreenState();
}

class _ClipPlayerScreenState extends State<ClipPlayerScreen> {
  late final String _url = reviewClipUrl(
    serverId: widget.server.id,
    camera: widget.review.camera,
    startTime: widget.review.startTime,
    endTime: widget.review.endTime,
  );
  late final Future<List<EventView>> _events = reviewEvents(serverId: widget.server.id, ids: widget.review.detections);
  late bool _reviewed = widget.reviewed ?? widget.review.reviewed;
  // La mise en page change avec l'orientation : sans cette clé, pivoter recréait le lecteur (et quittait le plein écran).
  final _playerKey = GlobalKey();

  Future<void> _toggleReviewed() async {
    final target = !_reviewed;
    final ok = await runAction(
      context,
      () => setReviewed(serverId: widget.server.id, ids: [widget.review.id], reviewed: target),
      target ? 'Marquée comme vue' : 'Marquée comme non vue',
    );
    if (!ok || !mounted) return;
    setState(() => _reviewed = target);
    widget.onChanged?.call(reviewed: target);
  }

  /// Marque vue et retient l'erreur : Réglages › « Réduire les fausses alertes » en tire des conseils.
  Future<void> _falseAlarm() async {
    final ok = await runAction(
      context,
      () => markFalseAlarm(serverId: widget.server.id, reviewId: widget.review.id),
      'Signalée. Conseils dans Réglages › Réduire les fausses alertes.',
    );
    if (!ok || !mounted) return;
    setState(() => _reviewed = true);
    widget.onChanged?.call(reviewed: true);
  }

  Future<void> _delete() async {
    if (!await confirmAction(
      context,
      'Supprimer cette review ?',
      'Le clip et les images seront effacés de Frigate.',
      action: 'Supprimer',
    )) {
      return;
    }
    if (!mounted) return;
    final ok = await runAction(
      context,
      () => deleteReviews(serverId: widget.server.id, ids: [widget.review.id]),
      'Review supprimée',
    );
    if (!ok || !mounted) return;
    widget.onChanged?.call(deleted: true);
    Navigator.of(context).pop();
  }

  List<Widget> _actions() {
    final r = widget.review;
    return [
      if (r.endTime != null) // clip MP4 d'une review terminée seulement
        mediaMenu([
          (
            what: 'la vidéo',
            url: mediaFileUrl(serverId: widget.server.id, kind: 'review', id: r.id),
            name: '${r.camera}-${r.id}.mp4',
            mime: 'video/mp4',
          ),
        ]),
      if (widget.next != null)
        IconButton(
          tooltip: 'Review suivante',
          icon: const Icon(Icons.skip_next),
          onPressed: () {
            final screen = widget.next!();
            if (screen == null) {
              say(context, 'Plus de review dans la liste chargée');
            } else {
              Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => screen));
            }
          },
        ),
      IconButton(
        tooltip: _reviewed ? 'Marquer comme non vue' : 'Marquer comme vue',
        onPressed: _toggleReviewed,
        icon: Icon(_reviewed ? Icons.mark_email_unread_outlined : Icons.done),
      ),
      PopupMenuButton<int>(
        tooltip: 'Plus',
        onSelected: (i) => switch (i) {
          0 => exportRange(
            context,
            widget.server,
            r.camera,
            r.startTime,
            r.endTime ?? DateTime.now().millisecondsSinceEpoch / 1000,
          ),
          1 => _delete(),
          _ => _falseAlarm(),
        },
        itemBuilder: (_) => const [
          PopupMenuItem(
            value: 2,
            child: ListTile(leading: Icon(Icons.thumb_down_outlined), title: Text('Ce n\'était rien')),
          ),
          PopupMenuItem(
            value: 0,
            child: ListTile(leading: Icon(Icons.save_alt), title: Text('Exporter vers Frigate')),
          ),
          PopupMenuItem(
            value: 1,
            child: ListTile(leading: Icon(Icons.delete_outline), title: Text('Supprimer')),
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.review;
    final start = localTime(r.startTime);
    final fullscreen = videoFullscreen(context);
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final player = VodPlayer(
      key: _playerKey,
      url: _url,
      startTime: widget.review.startTime - clipPadding,
      back: fullscreen && !isTv, // la télécommande a sa touche retour
    );
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: fullscreen
          ? null
          : AppBar(
              backgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              titleTextStyle: videoTitle(context),
              title: Text(r.title ?? r.camera),
              actions: _actions(),
              bottom: PreferredSize(
                preferredSize: Size.fromHeight(rowHeight(context, 20)),
                child: Text(
                  '${camLabel(r.camera)} · ${dayLabel(start, DateTime.now())} ${hourMinute(start)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            ),
      body: HideSystemBars(
        child: SafeArea(
          child: fullscreen
              ? player // téléphone en paysage : la vidéo seule, en grand
              : landscape
              ? Row(
                  children: [
                    Expanded(child: player),
                    SizedBox(
                      width: 360,
                      child: _Details(server: widget.server, review: r, events: _events),
                    ),
                  ],
                )
              : Column(
                  children: [
                    SizedBox(height: MediaQuery.sizeOf(context).width * 9 / 16, child: player),
                    Expanded(
                      child: _Details(server: widget.server, review: r, events: _events),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.server, required this.review, required this.events});
  final ServerView server;
  final ReviewView review;
  final Future<List<EventView>> events;

  @override
  Widget build(BuildContext context) {
    final r = review;
    const muted = TextStyle(color: Colors.white70);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (r.summary != null) Text(r.summary!, style: const TextStyle(color: Colors.white)),
        if (r.scene != null) ...[const SizedBox(height: 8), Text(r.scene!, style: muted)],
        if (r.zones.isNotEmpty) ...[const SizedBox(height: 8), Text('Zones : ${r.zones.join(', ')}', style: muted)],
        const SizedBox(height: 12),
        FutureBuilder(
          future: events,
          builder: (context, snap) {
            if (snap.hasError) return Text(describeError(snap.error!), style: muted);
            final list = snap.data;
            if (list == null) return const LinearProgressIndicator();
            return Column(
              children: [
                for (final e in list)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        e.imageUrl,
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        cacheWidth: 112,
                        errorBuilder: (_, _, _) => const SizedBox(width: 56, height: 56),
                      ),
                    ),
                    title: Text(eventTitle(e), style: const TextStyle(color: Colors.white)),
                    subtitle: Text(eventMeta(e), style: muted),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// « personne (Alice) ».
String eventTitle(EventView e) {
  final name = labelName(label: e.label);
  return e.subLabel == null ? name : '$name (${e.subLabel})';
}

String _same(String s) => s;

/// « 87 % · allée, porte ».
String eventMeta(EventView e) =>
    [if (e.score != null) '${(e.score! * 100).round()} %', if (e.zones.isNotEmpty) e.zones.join(', ')].join(' · ');
