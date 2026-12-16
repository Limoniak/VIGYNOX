import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'actions.dart';
import 'servers.dart' show describeError, platform;
import 'src/rust/api/browse.dart';
import 'src/rust/api/control.dart';
import 'src/rust/api/core.dart';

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
      _loading = false;
      _done = widget.server == null;
      _error = null;
    });
    final server = widget.server;
    if (server == null) return;
    final gen = _generation;
    listCameras(serverId: server.id).then((c) {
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

  void _changed(ReviewView r, {bool? reviewed, bool deleted = false}) {
    if (!mounted) return;
    setState(() {
      if (deleted) _items.remove(r);
      if (reviewed != null) _reviewed[r.id] = reviewed;
    });
  }

  Future<void> _markAllReviewed(ServerView server) async {
    final ids = [
      for (final r in _items)
        if (!_isReviewed(r)) r.id,
    ];
    if (ids.isEmpty) return;
    final ok = await runAction(
      context,
      () => setReviewed(serverId: server.id, ids: ids, reviewed: true),
      '${ids.length} marquée${ids.length > 1 ? 's' : ''} comme vue${ids.length > 1 ? 's' : ''}',
    );
    if (ok && mounted) setState(() => _reviewed.addAll({for (final id in ids) id: true}));
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    return Scaffold(
      appBar: AppBar(
        title: widget.title,
        actions: [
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
                preferredSize: const Size.fromHeight(104),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<SeverityDto>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: SeverityDto.alert, label: Text('Alertes')),
                            ButtonSegment(value: SeverityDto.detection, label: Text('Détections')),
                          ],
                          selected: {_severity},
                          onSelectionChanged: (s) {
                            _severity = s.first;
                            _reset();
                          },
                        ),
                      ),
                    ),
                    SizedBox(height: 56, child: _filters()),
                  ],
                ),
              ),
      ),
      body: server == null
          ? const Center(child: Text('Ajoutez un serveur dans l\'onglet Serveurs.'))
          : RefreshIndicator(onRefresh: _reset, child: _list(server)),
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
        }),
        _menu('Objet', Icons.category_outlined, _label, labels, (v) => _label = v),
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
    final picked = await showDatePicker(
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
  Widget _menu(String name, IconData icon, String? value, List<String> options, void Function(String?) set) {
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
          for (final o in options) PopupMenuItem(value: o, child: Text(o)),
        ],
        child: Chip(
          avatar: Icon(icon, size: 18),
          label: Text(value ?? name),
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
      rows.add(
        _ReviewCard(
          server: server,
          review: r,
          reviewed: _isReviewed(r),
          onChanged: ({reviewed, deleted = false}) => _changed(r, reviewed: reviewed, deleted: deleted),
        ),
      );
    }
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
  const _ReviewCard({required this.server, required this.review, required this.reviewed, required this.onChanged});
  final ServerView server;
  final ReviewView review;
  final bool reviewed;
  final ReviewChanged onChanged;

  @override
  Widget build(BuildContext context) {
    final r = review;
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final start = localTime(r.startTime);
    final end = r.endTime;
    final meta = [r.camera, hourMinute(start), if (end != null) durationLabel(end - r.startTime)].join(' · ');
    final title = r.title ?? (r.labels.isEmpty ? 'Activité' : r.labels.join(', '));
    final thumb = r.thumbUrl;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => ClipPlayerScreen(server: server, review: r, reviewed: reviewed, onChanged: onChanged),
          ),
        ),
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
                          if (r.threatLevel == 1) _Tag('Suspect', colors.tertiaryContainer, colors.onTertiaryContainer),
                          if ((r.threatLevel ?? 0) >= 2) _Tag('Menace', colors.errorContainer, colors.onErrorContainer),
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

/// Lecteur vidéo (HLS Frigate ou MP4 d'export) via le proxy du core, avec ses commandes.
/// Garde l'écran allumé pendant la lecture. Pincer pour zoomer.
class VodPlayer extends StatefulWidget {
  const VodPlayer({super.key, required this.url, this.hls = true});
  final String url;
  final bool hls;

  @override
  State<VodPlayer> createState() => _VodPlayerState();
}

class _VodPlayerState extends State<VodPlayer> {
  VideoPlayerController? _video;
  Object? _error;

  @override
  void initState() {
    super.initState();
    platform.invokeMethod('keepScreenOn', true);
    _open();
  }

  @override
  void didUpdateWidget(VodPlayer old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _open();
  }

  Future<void> _open() async {
    final old = _video;
    _video = null;
    setState(() => _error = null);
    await old?.dispose();
    try {
      final video = VideoPlayerController.networkUrl(
        Uri.parse(widget.url),
        formatHint: widget.hls ? VideoFormat.hls : null,
      );
      _video = video;
      await video.initialize();
      await video.play();
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    platform.invokeMethod('keepScreenOn', false);
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              describeError(_error!),
              style: const TextStyle(color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(onPressed: _open, child: const Text('Réessayer')),
          ],
        ),
      );
    }
    if (video == null || !video.value.isInitialized) return const Center(child: CircularProgressIndicator());
    return Column(
      children: [
        Expanded(
          child: InteractiveViewer(
            maxScale: 6,
            child: Center(
              child: AspectRatio(aspectRatio: video.value.aspectRatio, child: VideoPlayer(video)),
            ),
          ),
        ),
        VideoProgressIndicator(video, allowScrubbing: true, padding: const EdgeInsets.symmetric(horizontal: 16)),
        ValueListenableBuilder(
          valueListenable: video,
          builder: (context, v, _) => Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(_clock(v.position), style: const TextStyle(color: Colors.white70)),
              IconButton(
                tooltip: 'Reculer de 10 s',
                color: Colors.white,
                onPressed: () => video.seekTo(v.position - const Duration(seconds: 10)),
                icon: const Icon(Icons.replay_10),
              ),
              IconButton.filled(
                tooltip: v.isPlaying ? 'Pause' : 'Lecture',
                iconSize: 32,
                onPressed: v.isPlaying ? video.pause : video.play,
                icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
              ),
              IconButton(
                tooltip: 'Avancer de 10 s',
                color: Colors.white,
                onPressed: () => video.seekTo(v.position + const Duration(seconds: 10)),
                icon: const Icon(Icons.forward_10),
              ),
              TextButton(
                onPressed: () => video.setPlaybackSpeed(_nextSpeed(v.playbackSpeed)),
                child: Text(
                  '×${v.playbackSpeed.toStringAsFixed(v.playbackSpeed % 1 == 0 ? 0 : 1)}',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

const _speeds = [1.0, 2.0, 4.0, 8.0, 0.5];
double _nextSpeed(double current) => _speeds[(_speeds.indexOf(current) + 1) % _speeds.length];

String _clock(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
}

/// Écran noir plein écran avec un lecteur : enregistrements, clips d'objets, exports.
class VodScreen extends StatelessWidget {
  const VodScreen({
    super.key,
    required this.title,
    required this.subtitle,
    required this.url,
    this.hls = true,
    this.actions = const [],
  });
  final String title;
  final String subtitle;
  final String url;
  final bool hls;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.transparent,
      foregroundColor: Colors.white,
      title: Text(title),
      actions: actions,
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(20),
        child: Text(subtitle, style: const TextStyle(color: Colors.white70)),
      ),
    ),
    body: SafeArea(
      child: VodPlayer(url: url, hls: hls),
    ),
  );
}

/// Clip d'une review (HLS des enregistrements Frigate), avec son résumé et ses objets suivis.
class ClipPlayerScreen extends StatefulWidget {
  const ClipPlayerScreen({super.key, required this.server, required this.review, this.reviewed, this.onChanged});
  final ServerView server;
  final ReviewView review;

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
      IconButton(
        tooltip: _reviewed ? 'Marquer comme non vue' : 'Marquer comme vue',
        onPressed: _toggleReviewed,
        icon: Icon(_reviewed ? Icons.mark_email_unread_outlined : Icons.done),
      ),
      PopupMenuButton<int>(
        tooltip: 'Plus',
        onSelected: (i) => i == 0
            ? exportRange(
                context,
                widget.server,
                r.camera,
                r.startTime,
                r.endTime ?? DateTime.now().millisecondsSinceEpoch / 1000,
              )
            : _delete(),
        itemBuilder: (_) => const [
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
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final player = VodPlayer(url: _url);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: landscape
          ? null
          : AppBar(
              backgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              title: Text(r.title ?? r.camera),
              actions: _actions(),
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(20),
                child: Text(
                  '${r.camera} · ${dayLabel(start, DateTime.now())} ${hourMinute(start)}',
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            ),
      body: SafeArea(
        child: landscape
            ? player // paysage : la vidéo seule, en grand
            : Column(
                children: [
                  SizedBox(height: MediaQuery.sizeOf(context).width * 9 / 16 + 72, child: player),
                  Expanded(
                    child: _Details(server: widget.server, review: r, events: _events),
                  ),
                ],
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
String eventTitle(EventView e) => e.subLabel == null ? e.label : '${e.label} (${e.subLabel})';

/// « 87 % · allée, porte ».
String eventMeta(EventView e) =>
    [if (e.score != null) '${(e.score! * 100).round()} %', if (e.zones.isNotEmpty) e.zones.join(', ')].join(' · ');
