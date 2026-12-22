import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'motion.dart' show MotionTrack;
import 'player.dart' show wallClock;
import 'review.dart' show hourMinute;
import 'servers.dart' show describeError;
import 'src/rust/api/core.dart';
import 'src/rust/api/motion.dart' show MotionPoint, motionActivity;

/// Icône d'un objet Frigate (libellé anglais), pour la frise et la vidéo.
IconData labelIcon(String label) => switch (label) {
  'person' => Icons.person,
  'car' => Icons.directions_car,
  'dog' || 'cat' || 'bird' => Icons.pets,
  'bicycle' => Icons.pedal_bike,
  'motorcycle' => Icons.two_wheeler,
  'truck' || 'bus' => Icons.local_shipping,
  'package' => Icons.inventory_2,
  'face' => Icons.face,
  'license_plate' => Icons.pin,
  _ => Icons.visibility,
};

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
    this.filter,
    this.onReviews,
    this.onScrub,
    this.window,
  });
  final ServerView server;
  final String camera;
  final double from, to;

  /// Curseur (heure lue) ; aucun si null.
  final double? now;
  final void Function(double at) onSeek;
  final double? minutePx;

  /// Frise horizontale : secondes montrées à la fois, autour de [now] ; toute la période si null.
  final double? window;

  /// Secondes par barre de mouvement.
  final int scale;

  /// Reviews dessinées (toutes si null).
  final bool Function(ReviewView r)? filter;

  /// Reviews lues, à chaque chargement (le plus récent en premier).
  final void Function(List<ReviewView> reviews)? onReviews;

  /// Frise verticale, comme Tender : le curseur reste au milieu, la frise défile dessous et suit la lecture ;
  /// la faire défiler appelle [onScrub] avec l'instant arrivé sous le curseur.
  final void Function(double at)? onScrub;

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
  bool _userScroll = false; // défilement au doigt en cours (ne pas suivre la lecture)
  static const _zooms = [1.0, 2.0, 4.0, 8.0, 16.0];

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Zoom d'un cran ; l'instant sous le curseur y reste.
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
    if (widget.onScrub != null && widget.now != old.now && !_userScroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
    }
  }

  // La frise a une marge d'une demi-hauteur visible en haut et en bas : le décalage du défilement vaut
  // la position, dans la frise, de l'instant placé sous le curseur ; sa longueur utile, l'étendue maximale.

  /// Place l'instant lu sous le curseur.
  void _follow() {
    final now = widget.now;
    if (now == null || !_scroll.hasClients || _userScroll) return;
    final pos = _scroll.position;
    _scroll.jumpTo(((widget.to - now) / (widget.to - widget.from) * pos.maxScrollExtent).clamp(0, pos.maxScrollExtent));
  }

  /// Instant sous le curseur.
  double _center() {
    final pos = _scroll.position;
    if (pos.maxScrollExtent <= 0) return widget.to;
    return widget.to - pos.pixels / pos.maxScrollExtent * (widget.to - widget.from);
  }

  bool _onScroll(ScrollNotification n) {
    final scrub = widget.onScrub;
    if (scrub == null) return false;
    if (n is ScrollStartNotification && n.dragDetails != null) _userScroll = true;
    if (!_userScroll) return false;
    if (n is ScrollUpdateNotification) setState(() => _drag = _center());
    if (n is ScrollEndNotification) {
      _userScroll = false;
      final target = _center();
      setState(() => _drag = null);
      scrub(target);
    }
    return false;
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
          // Une review présente dans les deux listes n'est gardée qu'une fois (sa version alerte).
          _data = _Activity(
            track,
            {
              for (final r in [...detections, ...alerts]) r.id: r,
            }.values.toList(),
          );
          _error = null;
        });
        // Une review n'apparaît qu'une fois, même si les deux listes la renvoient.
        final unique = {
          for (final r in [...detections, ...alerts]) r.id: r,
        }.values.toList()..sort((a, b) => b.startTime.compareTo(a.startTime));
        w.onReviews?.call(unique);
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
    final t = _drag ?? widget.now;
    final scrolls = widget.minutePx != null;
    var from = widget.from, to = widget.to;
    final window = widget.window;
    if (window != null && to - from > window) {
      from = ((t ?? to) - window / 2).clamp(from, to - window);
      to = from + window;
    }
    final span = to - from;
    Widget strip(Size size, [double pad = 0]) {
      // Verticale : le haut est la fin de la période (le plus récent).
      double at(Offset p) => scrolls
          ? to - ((p.dy - pad) / (size.height - 2 * pad)).clamp(0, 1) * span
          : from + (p.dx / size.width).clamp(0, 1) * span;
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
              pad: pad,
              from: from,
              to: to,
              t: t,
              motion: _data.motion,
              reviews: widget.filter == null ? _data.reviews : _data.reviews.where(widget.filter!).toList(),
              scale: widget.scale,
              bar: colors.primary,
              alert: colors.error,
              detection: scrolls ? Colors.amber : Colors.orange,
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
                  NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: LayoutBuilder(
                      builder: (context, box) => SingleChildScrollView(
                        controller: _scroll,
                        child: strip(
                          Size(box.maxWidth, math.max(box.maxHeight, span / 60 * _px!) + box.maxHeight),
                          box.maxHeight / 2,
                        ),
                      ),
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
    this.pad = 0,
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

  /// Frise verticale : marge vide en haut et en bas.
  final double pad;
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

  /// Façon Tender, le récent en haut : heures et graduations à gauche, rail des objets (un badge par review),
  /// barres de mouvement centrées colorées selon l'intensité, durée des reviews en surbrillance, curseur avec
  /// bulle d'heure.
  void _paintVertical(Canvas canvas, Size size) {
    final span = to - from;
    const left = 48.0, rail = left + 18.0, badge = 22.0;
    final h = size.height - 2 * pad;
    final area = Rect.fromLTWH(left, pad, size.width - left, h);
    canvas.drawRRect(RRect.fromRectAndRadius(area, const Radius.circular(12)), Paint()..color = background);
    double y(double time) => pad + ((to - time) / span * h).clamp(0, h);

    final pxPerMin = h / (span / 60);
    final step = _step(pxPerMin, 28);
    final minor = step ~/ (step >= 3600 ? 4 : 3);
    final tick = Paint()..color = label.withValues(alpha: 0.35);
    for (var s = (from / minor).ceil() * minor.toDouble(); s <= to; s += minor) {
      final ty = y(s);
      final major = s % step == 0;
      canvas.drawRect(Rect.fromLTWH(left - (major ? 0 : 4), ty, major ? 8 : 4, 1), tick);
      if (!major) continue;
      final text = _hour(s);
      text.paint(canvas, Offset(left - 6 - text.width, (ty - text.height / 2).clamp(0.0, size.height - text.height)));
    }

    // Durée des reviews : surbrillance sur toute la largeur de la frise.
    final visible = [
      for (final r in reviews)
        if ((r.endTime ?? to) >= from && r.startTime <= to) r,
    ]..sort((a, b) => b.startTime.compareTo(a.startTime));
    for (final r in visible) {
      final top = y(r.endTime ?? to), bottom = math.max(y(r.startTime), top + 3);
      canvas.drawRect(
        Rect.fromLTRB(rail - 4, top, area.right, bottom),
        Paint()..color = (r.alert ? alert : Colors.white).withValues(alpha: r.alert ? 0.16 : 0.07),
      );
    }
    canvas.drawRect(
      Rect.fromLTWH(rail - 1, pad, 2, size.height - 2 * pad),
      Paint()..color = const Color(0xFF7C8AA5).withValues(alpha: 0.6),
    );

    // Mouvement : barres centrées, du jaune (faible) à l'orange (fort).
    final barsLeft = rail + badge / 2 + 8, room = area.right - 8 - barsLeft, mid = barsLeft + room / 2;
    final thick = math.max(1.5, scale / span * h * 0.7); // un vide entre deux barres
    for (var i = 0; i < motion.times.length; i++) {
      final level = (motion.levels[i] / 100).clamp(0.0, 1.0);
      if (level <= 0) continue;
      final w = math.max(0.08, level) * room;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(mid, y(motion.times[i] + scale / 2)), width: w, height: thick),
          Radius.circular(thick / 2),
        ),
        Paint()..color = Color.lerp(Colors.amber, Colors.deepOrange, level)!,
      );
    }

    // Badges d'objets sur le rail, au début de chaque review. Reviews trop proches : un badge (la plus récente)
    // avec leur nombre, rouge si l'une est une alerte.
    final groups = <(ReviewView, double, int, bool)>[];
    for (final r in visible) {
      final cy = y(r.startTime).clamp(badge / 2, size.height - badge / 2);
      final g = groups.lastOrNull;
      if (g != null && cy - g.$2 < badge + 2) {
        groups.last = (g.$1, g.$2, g.$3 + 1, g.$4 || r.alert);
      } else {
        groups.add((r, cy, 1, r.alert));
      }
    }
    for (final (r, cy, count, anyAlert) in groups) {
      final box = Rect.fromCenter(center: Offset(rail, cy), width: badge, height: badge);
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(6)),
        Paint()..color = anyAlert ? alert : detection,
      );
      final icon = labelIcon(r.labels.firstOrNull ?? '');
      final glyph = TextPainter(
        text: TextSpan(
          text: String.fromCharCode(icon.codePoint),
          style: TextStyle(fontFamily: icon.fontFamily, package: icon.fontPackage, fontSize: 16, color: Colors.black87),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      glyph.paint(canvas, box.center - Offset(glyph.width / 2, glyph.height / 2));
      if (count < 2) continue;
      final n = TextPainter(
        text: TextSpan(
          text: count > 9 ? '9+' : '$count',
          style: const TextStyle(color: Colors.black, fontSize: 9, fontWeight: FontWeight.w700),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final dot = box.topRight + const Offset(-2, 2);
      canvas.drawCircle(dot, math.max(n.width, n.height) / 2 + 2, Paint()..color = cursor);
      n.paint(canvas, dot - Offset(n.width / 2, n.height / 2));
    }

    final cur = t;
    if (cur == null) return;
    final cy = y(cur);
    canvas.drawRect(Rect.fromLTWH(left, cy - 1, area.width, 2), Paint()..color = cursor);
    final text = TextPainter(
      text: TextSpan(
        text: wallClock(DateTime.fromMillisecondsSinceEpoch((cur * 1000).round())),
        style: const TextStyle(color: Colors.black, fontSize: 11, fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final bubble = Rect.fromLTWH(
      area.right - text.width - 18,
      (cy - text.height / 2 - 3).clamp(0.0, size.height - text.height - 6),
      text.width + 12,
      text.height + 6,
    );
    canvas.drawRRect(RRect.fromRectAndRadius(bubble, const Radius.circular(8)), Paint()..color = cursor);
    text.paint(canvas, bubble.topLeft + const Offset(6, 3));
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
      old.t != t ||
      old.pad != pad ||
      old.motion != motion ||
      old.reviews != reviews ||
      old.from != from ||
      old.to != to;
}
