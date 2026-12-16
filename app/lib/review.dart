import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'servers.dart' show describeError, platform;
import 'src/rust/api/core.dart';

const _months = ['janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'];
const _weekdays = ['lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche'];

DateTime _local(double ts) => DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());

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
  List<CameraView> _cameras = [];
  final _items = <ReviewView>[];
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
      _camera = null;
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
      final page = await listReviews(
        serverId: server.id,
        severity: _severity,
        camera: _camera,
        before: _items.lastOrNull?.startTime,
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

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    return Scaffold(
      appBar: AppBar(
        title: widget.title,
        bottom: server == null
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(56),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Row(
                    children: [
                      SegmentedButton<SeverityDto>(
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
                      const SizedBox(width: 8),
                      Expanded(child: _cameraFilter()),
                    ],
                  ),
                ),
              ),
      ),
      body: server == null
          ? const Center(child: Text('Ajoutez un serveur dans l\'onglet Serveurs.'))
          : RefreshIndicator(onRefresh: _reset, child: _list(server)),
    );
  }

  Widget _cameraFilter() {
    return PopupMenuButton<String>(
      tooltip: 'Filtrer par caméra',
      onSelected: (c) {
        _camera = c.isEmpty ? null : c;
        _reset();
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: '', child: Text('Toutes les caméras')),
        for (final c in _cameras) PopupMenuItem(value: c.name, child: Text(c.name)),
      ],
      child: Chip(
        avatar: const Icon(Icons.videocam_outlined, size: 18),
        label: Text(_camera ?? 'Toutes', overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _list(ServerView server) {
    final now = DateTime.now();
    final rows = <Widget>[];
    String? lastDay;
    for (final r in _items) {
      final day = dayLabel(_local(r.startTime), now);
      if (day != lastDay) {
        rows.add(Padding(
          padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
          child: Text(day, style: Theme.of(context).textTheme.titleSmall),
        ));
        lastDay = day;
      }
      rows.add(_ReviewCard(server: server, review: r));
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
      children: [...rows, Padding(padding: const EdgeInsets.all(24), child: footer)],
    );
  }
}

class _ReviewCard extends StatelessWidget {
  const _ReviewCard({required this.server, required this.review});
  final ServerView server;
  final ReviewView review;

  @override
  Widget build(BuildContext context) {
    final r = review;
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final start = _local(r.startTime);
    final end = r.endTime;
    final meta = [r.camera, hourMinute(start), if (end != null) durationLabel(end - r.startTime)].join(' · ');
    final title = r.title ?? (r.labels.isEmpty ? 'Activité' : r.labels.join(', '));
    final thumb = r.thumbUrl;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => ClipPlayerScreen(server: server, review: r)),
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
                    Text(title, style: text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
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

/// Clip d'une review (HLS des enregistrements Frigate), via le proxy du core.
class ClipPlayerScreen extends StatefulWidget {
  const ClipPlayerScreen({super.key, required this.server, required this.review});
  final ServerView server;
  final ReviewView review;

  @override
  State<ClipPlayerScreen> createState() => _ClipPlayerScreenState();
}

class _ClipPlayerScreenState extends State<ClipPlayerScreen> {
  VideoPlayerController? _video;
  Object? _error;

  @override
  void initState() {
    super.initState();
    platform.invokeMethod('keepScreenOn', true);
    _open();
  }

  Future<void> _open() async {
    final r = widget.review;
    final old = _video;
    setState(() => _error = null);
    await old?.dispose();
    try {
      final url = reviewClipUrl(serverId: widget.server.id, camera: r.camera, startTime: r.startTime, endTime: r.endTime);
      final video = VideoPlayerController.networkUrl(Uri.parse(url), formatHint: VideoFormat.hls);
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
    final r = widget.review;
    final video = _video;
    final Widget body;
    if (_error != null) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(describeError(_error!), style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 12),
            FilledButton.tonal(onPressed: _open, child: const Text('Réessayer')),
          ],
        ),
      );
    } else if (video == null || !video.value.isInitialized) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = Column(
        children: [
          Expanded(
            child: Center(child: AspectRatio(aspectRatio: video.value.aspectRatio, child: VideoPlayer(video))),
          ),
          VideoProgressIndicator(video, allowScrubbing: true, padding: const EdgeInsets.symmetric(horizontal: 16)),
          ValueListenableBuilder(
            valueListenable: video,
            builder: (context, v, _) => Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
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
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
      );
    }
    final start = _local(r.startTime);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        title: Text(r.title ?? r.camera),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(20),
          child: Text(
            '${r.camera} · ${dayLabel(start, DateTime.now())} ${hourMinute(start)}',
            style: const TextStyle(color: Colors.white70),
          ),
        ),
      ),
      body: SafeArea(child: body),
    );
  }
}
