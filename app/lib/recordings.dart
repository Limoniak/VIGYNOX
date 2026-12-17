import 'package:material_ui/material_ui.dart';

import 'dart:math' as math;

import 'actions.dart';
import 'player.dart';
import 'motion.dart' show MotionTrack;
import 'review.dart';
import 'servers.dart' show describeError, platform;
import 'src/rust/api/browse.dart';
import 'src/rust/api/core.dart';
import 'src/rust/api/motion.dart' show motionActivity;

/// Enregistrements d'une caméra : jours, puis heures enregistrées ; une heure se lit d'un bloc.
class RecordingsScreen extends StatefulWidget {
  const RecordingsScreen({super.key, required this.server, required this.camera});
  final ServerView server;
  final CameraView camera;

  @override
  State<RecordingsScreen> createState() => _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  late Future<List<RecordingDayView>> _days = _load();
  int _selected = 0;

  Future<List<RecordingDayView>> _load() async {
    final tz = await platform.invokeMethod<String>('timezone') ?? 'UTC';
    return recordingDays(serverId: widget.server.id, camera: widget.camera.name, timezone: tz);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Enregistrements · ${widget.camera.name}')),
      body: FutureBuilder(
        future: _days,
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(describeError(snap.error!)),
                  TextButton(onPressed: () => setState(() => _days = _load()), child: const Text('Réessayer')),
                ],
              ),
            );
          }
          final days = snap.data;
          if (days == null) return const Center(child: CircularProgressIndicator());
          if (days.isEmpty) return const Center(child: Text('Aucun enregistrement.'));
          final day = days[_selected.clamp(0, days.length - 1)];
          final now = DateTime.now();
          return Column(
            children: [
              SizedBox(
                height: 56,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  children: [
                    for (final (i, d) in days.indexed)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(dayLabel(DateTime(d.year, d.month, d.day), now)),
                          selected: identical(d, day),
                          onSelected: (_) => setState(() => _selected = i),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(child: ListView(children: [for (final h in day.hours) _hourTile(context, day, h, now)])),
            ],
          );
        },
      ),
    );
  }

  Widget _hourTile(BuildContext context, RecordingDayView day, RecordingHourView h, DateTime now) {
    final start = DateTime(day.year, day.month, day.day, h.hour);
    final end = DateTime(day.year, day.month, day.day, h.hour + 1);
    final until = end.isAfter(now) ? now : end;
    final label = '${hourMinute(start)} – ${hourMinute(end)}';
    return ListTile(
      leading: const Icon(Icons.play_circle_outline),
      title: Text(label),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              durationLabel(h.duration),
              if (h.events > 0) '${h.events} événement${h.events > 1 ? 's' : ''}',
            ].join(' · '),
          ),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: (h.duration / 3600).clamp(0, 1)),
        ],
      ),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => VodScreen(
            title: widget.camera.name,
            subtitle: '${dayLabel(start, now)} · $label',
            startTime: start.millisecondsSinceEpoch / 1000 - clipPadding,
            actions: [
              IconButton(
                tooltip: 'Exporter cette heure vers Frigate',
                icon: const Icon(Icons.save_alt),
                onPressed: () => exportRange(
                  context,
                  widget.server,
                  widget.camera.name,
                  start.millisecondsSinceEpoch / 1000,
                  until.millisecondsSinceEpoch / 1000,
                ),
              ),
            ],
            timeline: (now, seek) => HourTimeline(
              server: widget.server,
              camera: widget.camera.name,
              from: start.millisecondsSinceEpoch / 1000,
              to: until.millisecondsSinceEpoch / 1000,
              now: now,
              onSeek: seek,
            ),
            // shortcut: une heure par lecture ; /vod refuse les plages trop longues (≈ 3 h, cf. Tender).
            url: reviewClipUrl(
              serverId: widget.server.id,
              camera: widget.camera.name,
              startTime: start.millisecondsSinceEpoch / 1000,
              endTime: until.millisecondsSinceEpoch / 1000,
            ),
          ),
        ),
      ),
    );
  }
}

/// Activité d'une heure enregistrée : mouvement et reviews d'une caméra.
class _HourActivity {
  _HourActivity(this.motion, this.reviews);
  final MotionTrack motion;
  final List<ReviewView> reviews;
}

/// Chronologie sous la vidéo, comme dans Frigate : barres de mouvement, alertes (rouge) et
/// détections (orange), curseur de lecture. Toucher ou glisser pour s'y déplacer.
class HourTimeline extends StatefulWidget {
  const HourTimeline({
    super.key,
    required this.server,
    required this.camera,
    required this.from,
    required this.to,
    required this.now,
    required this.onSeek,
  });
  final ServerView server;
  final String camera;
  final double from, to, now;
  final void Function(double at) onSeek;

  @override
  State<HourTimeline> createState() => _HourTimelineState();
}

class _HourTimelineState extends State<HourTimeline> {
  static const _scale = 30; // secondes par barre
  late final Future<_HourActivity> _activity = _load();
  double? _drag; // heure visée pendant un glissement

  Future<_HourActivity> _load() async {
    final id = widget.server.id;
    final (points, alerts, detections) = await (
      motionActivity(serverId: id, after: widget.from, before: widget.to, scale: _scale),
      listReviews(
        serverId: id,
        severity: SeverityDto.alert,
        camera: widget.camera,
        unreviewed: false,
        after: widget.from,
        before: widget.to,
        limit: 200,
      ),
      listReviews(
        serverId: id,
        severity: SeverityDto.detection,
        camera: widget.camera,
        unreviewed: false,
        after: widget.from,
        before: widget.to,
        limit: 200,
      ),
    ).wait;
    final track = MotionTrack();
    for (final p in points.where((p) => p.camera == widget.camera).toList()..sort((a, b) => a.time.compareTo(b.time))) {
      track.times.add(p.time);
      track.levels.add(p.motion);
    }
    return _HourActivity(track, [...detections, ...alerts]); // alertes peintes par-dessus
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FutureBuilder(
      future: _activity,
      builder: (context, snap) {
        // Sans données (compte, réseau), la frise reste utile pour se déplacer.
        final activity = snap.data ?? _HourActivity(MotionTrack(), const []);
        final t = _drag ?? widget.now;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, box) {
                  double at(double dx) => widget.from + (dx / box.maxWidth).clamp(0, 1) * (widget.to - widget.from);
                  return Semantics(
                    slider: true,
                    label: 'Chronologie : mouvement et événements',
                    value: wallClock(DateTime.fromMillisecondsSinceEpoch((t * 1000).round())),
                    child: GestureDetector(
                      onTapUp: (d) => widget.onSeek(at(d.localPosition.dx)),
                      onHorizontalDragUpdate: (d) => setState(() => _drag = at(d.localPosition.dx)),
                      onHorizontalDragEnd: (_) {
                        final target = _drag;
                        setState(() => _drag = null);
                        if (target != null) widget.onSeek(target);
                      },
                      child: CustomPaint(
                        size: Size(box.maxWidth, 64),
                        painter: _TimelinePainter(
                          from: widget.from,
                          to: widget.to,
                          t: t,
                          motion: activity.motion,
                          reviews: activity.reviews,
                          scale: _scale,
                          bar: colors.primary,
                          alert: colors.error,
                          detection: Colors.orange,
                          cursor: colors.onSurface,
                          background: colors.surfaceContainerHighest,
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (var m = 0; m <= 60; m += 15)
                    Text(
                      hourMinute(DateTime.fromMillisecondsSinceEpoch(((widget.from + m * 60) * 1000).round())),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.white70),
                    ),
                ],
              ),
              if (snap.hasError)
                Text(
                  'Activité indisponible : ${describeError(snap.error!)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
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
  });
  final double from, to, t;
  final MotionTrack motion;
  final List<ReviewView> reviews;
  final int scale;
  final Color bar, alert, detection, cursor, background;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)),
      Paint()..color = background,
    );
    final span = to - from;
    if (span <= 0) return;
    double x(double time) => ((time - from) / span * size.width).clamp(0, size.width);
    // Bande du haut : reviews (une review en cours va jusqu'à la fin de la frise).
    for (final r in reviews) {
      if ((r.endTime ?? to) < from || r.startTime > to) continue; // hors de la frise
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
      final h = (level / 100).clamp(0.08, 1) * (size.height - 22);
      canvas.drawRect(Rect.fromLTWH(x(motion.times[i]), size.height - 4 - h, width, h), p);
    }
    canvas.drawRect(Rect.fromLTWH(x(t) - 1, 0, 2, size.height), Paint()..color = cursor);
  }

  @override
  bool shouldRepaint(_TimelinePainter old) =>
      old.t != t || old.motion != motion || old.reviews != reviews || old.bar != bar;
}
