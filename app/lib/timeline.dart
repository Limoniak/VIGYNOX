import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'motion.dart' show MotionTrack;
import 'player.dart' show wallClock;
import 'review.dart' show hourMinute;
import 'servers.dart' show describeError;
import 'src/rust/api/core.dart';
import 'src/rust/api/motion.dart' show MotionPoint, motionActivity;

/// Mouvement et reviews d'une caméra sur une période.
class _Activity {
  const _Activity(this.motion, this.reviews);
  final MotionTrack motion;
  final List<ReviewView> reviews;
}

/// Chronologie d'une caméra, comme dans Frigate : barres de mouvement, alertes (rouge) et
/// détections (orange), heures, curseur.
///
/// Sans [minutePx], la frise est horizontale et tient dans la largeur : toucher ou glisser pour se déplacer.
/// Avec [minutePx], elle est verticale (le plus récent en haut, comme Frigate sur mobile), occupe toute
/// la hauteur donnée et défile ; seul le toucher choisit un instant.
class ActivityTimeline extends StatefulWidget {
  const ActivityTimeline({
    super.key,
    required this.server,
    required this.camera,
    required this.from,
    required this.to,
    required this.onSeek,
    this.now,
    this.minutePx,
    this.scale = 30,
  });
  final ServerView server;
  final String camera;
  final double from, to;

  /// Curseur (heure lue) ; aucun si null.
  final double? now;
  final void Function(double at) onSeek;
  final double? minutePx;

  /// Secondes par barre de mouvement.
  final int scale;

  @override
  State<ActivityTimeline> createState() => _ActivityTimelineState();
}

class _ActivityTimelineState extends State<ActivityTimeline> {
  _Activity _data = _Activity(MotionTrack(), const []);
  Object? _error;
  double? _drag; // heure visée pendant un glissement
  int _loads = 0; // ignore une réponse dépassée par une plus récente
  late double? _px = widget.minutePx; // zoom de la frise verticale (pixels par minute)
  final _scroll = ScrollController();
  static const _zooms = [1.0, 2.0, 4.0, 8.0, 16.0];

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Zoom d'un cran ; l'instant en haut de l'écran reste en haut.
  void _zoom(int dir) {
    final i = _zooms.indexOf(_px!) + dir;
    if (i < 0 || i >= _zooms.length) return;
    final factor = _zooms[i] / _px!;
    final offset = _scroll.hasClients ? _scroll.offset * factor : 0.0;
    setState(() => _px = _zooms[i]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(offset.clamp(0, _scroll.position.maxScrollExtent));
    });
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ActivityTimeline old) {
    super.didUpdateWidget(old);
    if (old.from != widget.from || old.to != widget.to || old.camera != widget.camera) _load();
  }

  Future<void> _load() async {
    final n = ++_loads;
    final w = widget, id = w.server.id;
    Future<List<ReviewView>> reviews(SeverityDto s) => listReviews(
      serverId: id,
      severity: s,
      camera: w.camera,
      unreviewed: false,
      after: w.from,
      before: w.to,
      limit: 200,
    );
    try {
      final (points, alerts, detections) = await (
        motionActivity(serverId: id, after: w.from, before: w.to, scale: w.scale, camera: w.camera),
        reviews(SeverityDto.alert),
        reviews(SeverityDto.detection),
      ).wait;
      final track = MotionTrack();
      for (final p in points.where((p) => p.camera == w.camera).toList()..sort((a, b) => a.time.compareTo(b.time))) {
        track.times.add(p.time);
        track.levels.add(p.motion);
      }
      // Alertes peintes par-dessus les détections.
      if (mounted && n == _loads) {
        setState(() {
          _data = _Activity(track, [...detections, ...alerts]);
          _error = null;
        });
      }
    } on ParallelWaitError<
      (List<MotionPoint>?, List<ReviewView>?, List<ReviewView>?),
      (AsyncError?, AsyncError?, AsyncError?)
    > catch (e) {
      // Garde la frise précédente : utile même sans la dernière mise à jour.
      final first = e.errors.$1 ?? e.errors.$2 ?? e.errors.$3;
      if (mounted && n == _loads) setState(() => _error = first?.error ?? e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final span = widget.to - widget.from;
    final t = _drag ?? widget.now;
    final scrolls = widget.minutePx != null;
    Widget strip(Size size) {
      // Verticale : le haut est la fin de la période (le plus récent).
      double at(Offset p) => scrolls
          ? widget.to - (p.dy / size.height).clamp(0, 1) * span
          : widget.from + (p.dx / size.width).clamp(0, 1) * span;
      return Semantics(
        slider: !scrolls,
        button: scrolls,
        label: scrolls ? 'Chronologie : toucher un instant pour revoir l\'enregistrement' : 'Chronologie',
        value: t == null ? null : wallClock(DateTime.fromMillisecondsSinceEpoch((t * 1000).round())),
        child: GestureDetector(
          onTapUp: (d) => widget.onSeek(at(d.localPosition)),
          onHorizontalDragUpdate: scrolls ? null : (d) => setState(() => _drag = at(d.localPosition)),
          onHorizontalDragEnd: scrolls
              ? null
              : (_) {
                  final target = _drag;
                  setState(() => _drag = null);
                  if (target != null) widget.onSeek(target);
                },
          child: CustomPaint(
            size: size,
            painter: _TimelinePainter(
              vertical: scrolls,
              from: widget.from,
              to: widget.to,
              t: t,
              motion: _data.motion,
              reviews: _data.reviews,
              scale: widget.scale,
              bar: colors.primary,
              alert: colors.error,
              detection: Colors.orange,
              cursor: Colors.white,
              background: const Color(0xFF26262B),
              label: Colors.white70,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Column(
        mainAxisSize: scrolls ? MainAxisSize.max : MainAxisSize.min,
        children: [
          if (!scrolls) LayoutBuilder(builder: (context, box) => strip(Size(box.maxWidth, 76))),
          if (scrolls)
            Expanded(
              child: Stack(
                children: [
                  LayoutBuilder(
                    builder: (context, box) => SingleChildScrollView(
                      controller: _scroll,
                      child: strip(Size(box.maxWidth, math.max(box.maxHeight, span / 60 * _px!))),
                    ),
                  ),
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: Column(
                      children: [
                        IconButton.filledTonal(
                          tooltip: 'Zoomer la chronologie',
                          onPressed: _px == _zooms.last ? null : () => _zoom(1),
                          icon: const Icon(Icons.zoom_in),
                        ),
                        IconButton.filledTonal(
                          tooltip: 'Dézoomer la chronologie',
                          onPressed: _px == _zooms.first ? null : () => _zoom(-1),
                          icon: const Icon(Icons.zoom_out),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Activité indisponible : ${describeError(_error!)}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70),
              ),
            ),
        ],
      ),
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.vertical,
    required this.from,
    required this.to,
    required this.t,
    required this.motion,
    required this.reviews,
    required this.scale,
    required this.bar,
    required this.alert,
    required this.detection,
    required this.cursor,
    required this.background,
    required this.label,
  });
  final bool vertical;
  final double from, to;
  final double? t;
  final MotionTrack motion;
  final List<ReviewView> reviews;
  final int scale;
  final Color bar, alert, detection, cursor, background, label;

  static const _labelsHeight = 16.0;

  TextPainter _hour(double s) => TextPainter(
    text: TextSpan(
      text: hourMinute(DateTime.fromMillisecondsSinceEpoch((s * 1000).round())),
      style: TextStyle(color: label, fontSize: 11),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  /// Graduation : l'intervalle le plus fin qui laisse la place d'écrire l'heure (en secondes).
  static int _step(double pxPerMin, double room) =>
      [5, 10, 15, 30, 60, 120, 240].firstWhere((m) => m * pxPerMin >= room, orElse: () => 480) * 60;

  @override
  void paint(Canvas canvas, Size size) {
    if (to - from <= 0) return;
    vertical ? _paintVertical(canvas, size) : _paintHorizontal(canvas, size);
  }

  /// Heures à gauche, bande des reviews, puis barres de mouvement vers la droite ; le récent en haut.
  void _paintVertical(Canvas canvas, Size size) {
    final span = to - from;
    const left = 48.0, band = 10.0, gap = 6.0;
    final area = Rect.fromLTWH(left, 0, size.width - left, size.height);
    canvas.drawRRect(RRect.fromRectAndRadius(area, const Radius.circular(12)), Paint()..color = background);
    double y(double time) => ((to - time) / span * size.height).clamp(0, size.height);

    final step = _step(size.height / (span / 60), 28);
    final tick = Paint()..color = label.withValues(alpha: 0.25);
    for (var s = (from / step).ceil() * step.toDouble(); s <= to; s += step) {
      final ty = y(s);
      canvas.drawRect(Rect.fromLTWH(left, ty, area.width, 1), tick);
      final text = _hour(s);
      text.paint(canvas, Offset(left - 6 - text.width, (ty - text.height / 2).clamp(0.0, size.height - text.height)));
    }

    final bandLeft = left + gap;
    for (final r in reviews) {
      if ((r.endTime ?? to) < from || r.startTime > to) continue;
      final top = y(r.endTime ?? to), bottom = math.max(y(r.startTime), top + 3);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTRB(bandLeft, top, bandLeft + band, bottom), const Radius.circular(4)),
        Paint()..color = r.alert ? alert : detection,
      );
    }

    final barsLeft = bandLeft + band + gap, room = size.width - barsLeft - gap;
    final p = Paint()..color = bar;
    final thick = math.max(1.0, scale / span * size.height - 1);
    for (var i = 0; i < motion.times.length; i++) {
      final level = motion.levels[i];
      if (level <= 0) continue;
      final w = (level / 100).clamp(0.08, 1) * room;
      canvas.drawRect(Rect.fromLTWH(barsLeft, y(motion.times[i] + scale), w, thick), p);
    }

    final cur = t;
    if (cur != null) canvas.drawRect(Rect.fromLTWH(left, y(cur), area.width, 2), Paint()..color = cursor);
  }

  void _paintHorizontal(Canvas canvas, Size size) {
    final span = to - from;
    final h = size.height - _labelsHeight;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, size.width, h), const Radius.circular(12)),
      Paint()..color = background,
    );
    double x(double time) => ((time - from) / span * size.width).clamp(0, size.width);

    // Graduations : l'intervalle le plus fin qui laisse la place d'écrire l'heure.
    final step = _step(size.width / (span / 60), 56);
    final tick = Paint()..color = label.withValues(alpha: 0.25);
    for (var s = (from / step).ceil() * step.toDouble(); s <= to; s += step) {
      final tx = x(s);
      canvas.drawRect(Rect.fromLTWH(tx, 0, 1, h), tick);
      final text = _hour(s);
      final left = (tx - text.width / 2).clamp(0.0, size.width - text.width);
      text.paint(canvas, Offset(left, h + 2));
    }

    // Bande du haut : reviews (une review en cours va jusqu'à la fin de la frise).
    for (final r in reviews) {
      if ((r.endTime ?? to) < from || r.startTime > to) continue;
      final left = x(r.startTime), right = math.max(x(r.endTime ?? to), left + 3);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTRB(left, 4, right, 14), const Radius.circular(4)),
        Paint()..color = r.alert ? alert : detection,
      );
    }

    // Barres de mouvement, sous la bande.
    final p = Paint()..color = bar;
    final width = math.max(1.0, scale / span * size.width - 1);
    for (var i = 0; i < motion.times.length; i++) {
      final level = motion.levels[i];
      if (level <= 0) continue;
      final bh = (level / 100).clamp(0.08, 1) * (h - 22);
      canvas.drawRect(Rect.fromLTWH(x(motion.times[i]), h - 4 - bh, width, bh), p);
    }

    final cur = t;
    if (cur != null) canvas.drawRect(Rect.fromLTWH(x(cur) - 1, 0, 2, h), Paint()..color = cursor);
  }

  @override
  bool shouldRepaint(_TimelinePainter old) =>
      old.t != t || old.motion != motion || old.reviews != reviews || old.from != from || old.to != to;
}
