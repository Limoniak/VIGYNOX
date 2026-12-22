import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'tv.dart';
import 'player.dart';
import 'review.dart' show dayLabel, decimal, hourMinute, localTime;
import 'src/rust/api/core.dart';
import 'src/rust/api/motion.dart';
import 'ui.dart';

double _now() => DateTime.now().millisecondsSinceEpoch / 1000;
double _ts(DateTime d) => d.millisecondsSinceEpoch / 1000;

/// Activité d'une caméra : pas de `scale` secondes, triés par heure.
class MotionTrack {
  final times = <double>[];
  final levels = <double>[];

  /// Mouvement (0–100) dans le pas qui contient `t`, 0 sinon.
  double at(double t, int scale) {
    var lo = 0, hi = times.length - 1, found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      if (times[mid] <= t) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return found >= 0 && t < times[found] + scale ? levels[found] : 0;
  }
}

/// Vue Mouvement : l'image de chaque caméra au même instant, avec sa frise d'activité.
/// Glisser sur la frise pour se déplacer dans le temps, ou lire en accéléré.
class MotionScreen extends StatefulWidget {
  const MotionScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<MotionScreen> createState() => _MotionScreenState();
}

class _MotionScreenState extends State<MotionScreen> {
  static const _scale = 30;
  DateTime? _day; // jour choisi, sinon les dernières 24 h
  late double _after, _before;
  List<CameraView> _cameras = [];
  Map<String, MotionTrack> _tracks = {};
  List<double> _motionTimes = []; // pas avec du mouvement, toutes caméras, triés
  Object? _error;
  bool _loading = true;
  double _t = 0; // instant affiché
  double _frameT = 0; // instant des images (suit _t, moins souvent pendant un glissement)
  Timer? _frameTimer;
  Timer? _play;
  double _speed = 8;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _frameTimer?.cancel();
    _play?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final day = _day;
    final now = _now();
    _before = day == null ? now : (_ts(DateTime(day.year, day.month, day.day + 1))).clamp(0, now).toDouble();
    _after = day == null ? now - 86400 : _ts(DateTime(day.year, day.month, day.day));
    _stop();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cams = await listCameras(serverId: widget.server.id);
      final points = await motionActivity(serverId: widget.server.id, after: _after, before: _before, scale: _scale);
      final tracks = {for (final c in cams) c.name: MotionTrack()};
      final times = <double>{};
      for (final p in points) {
        final track = tracks[p.camera];
        if (track == null) continue;
        track.times.add(p.time);
        track.levels.add(p.motion);
        if (p.motion > 0) times.add(p.time);
      }
      if (!mounted) return;
      setState(() {
        _cameras = cams;
        _tracks = tracks;
        _motionTimes = times.toList()..sort();
        // Départ : le dernier mouvement de la période, sinon sa fin.
        _t = _frameT = _motionTimes.isEmpty ? _before - 60 : _motionTimes.last;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _seek(double t, {bool now = false}) {
    setState(() => _t = t.clamp(_after, _before - 1).toDouble());
    if (now) {
      _frameTimer?.cancel();
      setState(() => _frameT = _t);
      return;
    }
    // Pendant un glissement : une nouvelle image au plus toutes les 400 ms.
    _frameTimer ??= Timer(const Duration(milliseconds: 400), () {
      _frameTimer = null;
      if (mounted) setState(() => _frameT = _t);
    });
  }

  void _jump(int dir) {
    final next = dir > 0
        ? _motionTimes.where((x) => x > _t + _scale).firstOrNull
        : _motionTimes.lastWhere((x) => x < _t - _scale, orElse: () => -1);
    if (next != null && next >= 0) _seek(next, now: true);
  }

  void _togglePlay() {
    if (_play != null) return _stop();
    setState(() {
      _play = Timer.periodic(const Duration(milliseconds: 600), (_) {
        if (_t >= _before - 2) return _stop();
        _seek(_t + _speed * 0.6, now: true);
      });
    });
  }

  void _stop() {
    _play?.cancel();
    if (mounted) setState(() => _play = null);
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final d = await pickDate(
      context: context,
      initialDate: _day ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: now,
    );
    if (d == null) return;
    _day = d;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = localTime(_t);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Mouvement'),
        actions: [
          IconButton(tooltip: 'Choisir le jour', onPressed: _pickDay, icon: const Icon(Icons.calendar_today)),
          if (_day != null)
            IconButton(
              tooltip: 'Dernières 24 h',
              onPressed: () {
                _day = null;
                _load();
              },
              icon: const Icon(Icons.update),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: _error != null
            ? ErrorView(_error!, server: widget.server, onRetry: _load)
            : _loading
            ? const Loading()
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Text(
                      '${dayLabel(t, DateTime.now())} · ${wallClock(t)}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  _Scrubber(
                    after: _after,
                    before: _before,
                    t: _t,
                    tracks: _tracks.values.toList(),
                    scale: _scale,
                    onSeek: _seek,
                    onEnd: () => _seek(_t, now: true),
                  ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      IconButton(
                        tooltip: 'Mouvement précédent',
                        onPressed: () => _jump(-1),
                        icon: const Icon(Icons.skip_previous),
                      ),
                      IconButton.filled(
                        tooltip: _play == null ? 'Lire en accéléré' : 'Pause',
                        onPressed: _togglePlay,
                        icon: Icon(_play == null ? Icons.play_arrow : Icons.pause),
                      ),
                      IconButton(
                        tooltip: 'Mouvement suivant',
                        onPressed: () => _jump(1),
                        icon: const Icon(Icons.skip_next),
                      ),
                      const SizedBox(width: 8),
                      SegmentedButton<double>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: 4, label: FitText('×4')),
                          ButtonSegment(value: 8, label: FitText('×8')),
                          ButtonSegment(value: 16, label: FitText('×16')),
                        ],
                        selected: {_speed},
                        onSelectionChanged: (s) => setState(() => _speed = s.first),
                      ),
                    ],
                  ),
                  Expanded(
                    child: GridView.builder(
                      padding: const EdgeInsets.all(12),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 420,
                        childAspectRatio: 16 / 11,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                      ),
                      itemCount: _cameras.length,
                      itemBuilder: (context, i) {
                        final cam = _cameras[i];
                        return _MotionTile(
                          server: widget.server,
                          camera: cam,
                          frameT: _frameT,
                          moving: (_tracks[cam.name]?.at(_t, _scale) ?? 0) > 0,
                          onOpen: () => _openRecording(cam),
                          onSearch: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => MotionSearchScreen(
                                server: widget.server,
                                camera: cam,
                                after: _after,
                                before: _before,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  void _openRecording(CameraView cam) {
    _stop();
    final end = (_t + 1800).clamp(_t + 1, _now()).toDouble();
    final start = localTime(_t);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => VodScreen(
          title: cam.name,
          subtitle: '${dayLabel(start, DateTime.now())} · ${hourMinute(start)}',
          startTime: _t - clipPadding,
          url: reviewClipUrl(serverId: widget.server.id, camera: cam.name, startTime: _t, endTime: end),
        ),
      ),
    );
  }
}

/// Frise de toutes les caméras (le maximum à chaque instant) ; glisser pour se déplacer.
class _Scrubber extends StatelessWidget {
  const _Scrubber({
    required this.after,
    required this.before,
    required this.t,
    required this.tracks,
    required this.scale,
    required this.onSeek,
    required this.onEnd,
  });
  final double after, before, t;
  final List<MotionTrack> tracks;
  final int scale;
  final void Function(double) onSeek;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: LayoutBuilder(
        builder: (context, box) {
          double at(double dx) => after + (dx / box.maxWidth).clamp(0, 1) * (before - after);
          return Semantics(
            slider: true,
            label: 'Frise du mouvement',
            child: GestureDetector(
              onTapDown: (d) => onSeek(at(d.localPosition.dx)),
              onTapUp: (_) => onEnd(),
              onHorizontalDragUpdate: (d) => onSeek(at(d.localPosition.dx)),
              onHorizontalDragEnd: (_) => onEnd(),
              child: CustomPaint(
                size: Size(box.maxWidth, 56),
                painter: _ActivityPainter(
                  after: after,
                  before: before,
                  t: t,
                  tracks: tracks,
                  bar: colors.primary,
                  cursor: colors.error,
                  background: colors.surfaceContainerHighest,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ActivityPainter extends CustomPainter {
  _ActivityPainter({
    required this.after,
    required this.before,
    required this.t,
    required this.tracks,
    required this.bar,
    required this.cursor,
    required this.background,
  });
  final double after, before, t;
  final List<MotionTrack> tracks;
  final Color bar, cursor, background;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)),
      Paint()..color = background,
    );
    final span = before - after;
    if (span <= 0) return;
    // Une colonne par pixel : le maximum des caméras.
    final cols = List<double>.filled(size.width.ceil() + 1, 0);
    for (final tr in tracks) {
      for (var i = 0; i < tr.times.length; i++) {
        final x = ((tr.times[i] - after) / span * size.width).floor();
        if (x >= 0 && x < cols.length && tr.levels[i] > cols[x]) cols[x] = tr.levels[i];
      }
    }
    final p = Paint()..color = bar;
    for (var x = 0; x < cols.length; x++) {
      if (cols[x] <= 0) continue;
      final h = (cols[x] / 100).clamp(0.1, 1) * (size.height - 8);
      canvas.drawRect(Rect.fromLTWH(x.toDouble(), size.height - 4 - h, 1, h), p);
    }
    final cx = (t - after) / span * size.width;
    canvas.drawRect(Rect.fromLTWH(cx - 1, 0, 2, size.height), Paint()..color = cursor);
  }

  @override
  bool shouldRepaint(_ActivityPainter old) => old.t != t || old.tracks != tracks || old.bar != bar;
}

class _MotionTile extends StatelessWidget {
  const _MotionTile({
    required this.server,
    required this.camera,
    required this.frameT,
    required this.moving,
    required this.onOpen,
    required this.onSearch,
  });
  final ServerView server;
  final CameraView camera;
  final double frameT;
  final bool moving;
  final VoidCallback onOpen;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: 20,
      child: Material(
        color: colors.surfaceContainerHighest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: moving ? colors.error : Colors.transparent, width: 3),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.network(
                recordingFrameUrl(serverId: server.id, camera: camera.name, time: frameT, height: 270),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => Center(
                  child: Text('Pas d\'enregistrement', style: TextStyle(color: colors.outline)),
                ),
              ),
              Positioned(
                left: 8,
                bottom: 8,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(100)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    child: Text(camera.label, style: const TextStyle(color: Colors.white)),
                  ),
                ),
              ),
              Positioned(
                right: 4,
                top: 4,
                child: IconButton.filledTonal(
                  tooltip: 'Rechercher un mouvement dans une zone',
                  onPressed: onSearch,
                  icon: const Icon(Icons.manage_search),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Recherche de mouvement (Frigate 0.18+) : dessiner une zone, puis trouver chaque instant où elle a changé.
class MotionSearchScreen extends StatefulWidget {
  const MotionSearchScreen({
    super.key,
    required this.server,
    required this.camera,
    required this.after,
    required this.before,
  });
  final ServerView server;
  final CameraView camera;
  final double after, before;

  @override
  State<MotionSearchScreen> createState() => _MotionSearchScreenState();
}

class _MotionSearchScreenState extends State<MotionSearchScreen> {
  final _points = <Offset>[]; // normalisés 0–1
  double _minArea = 5;
  String? _job;
  MotionSearchView? _status;
  Object? _error;
  Timer? _poll;

  @override
  void dispose() {
    _poll?.cancel();
    final job = _job;
    if (job != null && _running) {
      cancelMotionSearch(serverId: widget.server.id, camera: widget.camera.name, jobId: job).ignore();
    }
    super.dispose();
  }

  bool get _running => _status == null ? _job != null : (_status!.status == 'queued' || _status!.status == 'running');

  Future<void> _start() async {
    setState(() {
      _error = null;
      _status = null;
    });
    try {
      final job = await startMotionSearch(
        serverId: widget.server.id,
        camera: widget.camera.name,
        start: widget.after,
        end: widget.before,
        polygon: [
          for (final p in _points) ...[p.dx, p.dy],
        ],
        minArea: _minArea,
      );
      if (!mounted) return;
      setState(() => _job = job);
      _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => _refresh());
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _refresh() async {
    final job = _job;
    if (job == null) return;
    try {
      final s = await motionSearchStatus(serverId: widget.server.id, camera: widget.camera.name, jobId: job);
      if (!mounted) return;
      setState(() => _status = s);
      if (!_running) _poll?.cancel();
    } catch (e) {
      _poll?.cancel();
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = _status;
    final from = localTime(widget.after), to = localTime(widget.before);
    return Scaffold(
      appBar: AppBar(title: Text('Recherche · ${widget.camera.label}')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('Touchez l\'image pour tracer la zone à surveiller (3 points au moins).'),
            const SizedBox(height: 8),
            FitImage(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: LayoutBuilder(
                    builder: (context, box) => GestureDetector(
                      onTapUp: _job != null && _running
                          ? null
                          : (d) => setState(
                              () => _points.add(
                                Offset(d.localPosition.dx / box.maxWidth, d.localPosition.dy / box.maxHeight),
                              ),
                            ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          // BoxFit.fill : la position touchée correspond exactement aux coordonnées normalisées de l'image.
                          Image.network(
                            snapshotUrl(serverId: widget.server.id, camera: widget.camera.name, height: 540),
                            fit: BoxFit.fill,
                            errorBuilder: (_, _, _) => ColoredBox(color: colors.surfaceContainerHighest),
                          ),
                          CustomPaint(painter: _PolygonPainter(_points, colors.primary)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Période : ${dayLabel(from, DateTime.now())} ${hourMinute(from)} → ${dayLabel(to, DateTime.now())} ${hourMinute(to)}',
            ),
            const SizedBox(height: 8),
            Text('Changement minimal : ${_minArea.round()} %'),
            Slider(
              value: _minArea,
              min: 1,
              max: 50,
              divisions: 49,
              label: '${_minArea.round()} %',
              onChanged: (v) => setState(() => _minArea = v),
            ),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _points.isEmpty || _running ? null : () => setState(_points.clear),
                  icon: const Icon(Icons.clear),
                  label: const Text('Effacer la zone'),
                ),
                FilledButton.icon(
                  onPressed: _points.length < 3 || _running ? null : _start,
                  icon: const Icon(Icons.search),
                  label: const Text('Rechercher'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_error != null) Text(describeError(_error!), style: TextStyle(color: colors.error)),
            if (_job != null && _running) ...[
              LinearProgressIndicator(value: status?.progress),
              const SizedBox(height: 8),
              const Text('Recherche en cours sur le serveur…'),
            ],
            if (status != null && !_running && status.status != 'success')
              Text(status.message ?? 'Recherche ${status.status}', style: TextStyle(color: colors.error)),
            if (status != null && status.status == 'success' && status.hits.isEmpty)
              const Text('Aucun changement trouvé.'),
            for (final h in status?.hits ?? <MotionHit>[])
              ListTile(
                leading: const Icon(Icons.play_circle_outline),
                title: Text('${dayLabel(localTime(h.time), DateTime.now())} · ${wallClock(localTime(h.time))}'),
                subtitle: Text('${decimal(h.change)} % de la zone a changé'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => VodScreen(
                      title: widget.camera.name,
                      subtitle: wallClock(localTime(h.time)),
                      startTime: h.time - 5 - clipPadding,
                      url: reviewClipUrl(
                        serverId: widget.server.id,
                        camera: widget.camera.name,
                        startTime: h.time - 5,
                        endTime: (h.time + 60).clamp(h.time, _now()).toDouble(),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PolygonPainter extends CustomPainter {
  _PolygonPainter(this.points, this.color);
  final List<Offset> points;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final pts = [for (final p in points) Offset(p.dx * size.width, p.dy * size.height)];
    final path = Path()..addPolygon(pts, true);
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.25));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    for (final p in pts) {
      canvas.drawCircle(p, 5, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_PolygonPainter old) => true;
}
