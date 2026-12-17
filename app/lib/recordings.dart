import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'player.dart';
import 'review.dart';
import 'servers.dart' show describeError, platform;
import 'src/rust/api/browse.dart';
import 'src/rust/api/core.dart';
import 'timeline.dart';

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
      appBar: AppBar(title: Text('Enregistrements · ${widget.camera.label}')),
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
      onTap: () => openRecording(
        context,
        widget.server,
        widget.camera.name,
        start.millisecondsSinceEpoch / 1000,
        until.millisecondsSinceEpoch / 1000,
      ),
    );
  }
}

/// Lit l'enregistrement d'une caméra de [from] à [to] (secondes Unix), avec sa chronologie.
void openRecording(BuildContext context, ServerView server, String camera, double from, double to) {
  final start = localTime(from), end = localTime(to);
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => VodScreen(
        title: camera,
        subtitle: '${dayLabel(start, DateTime.now())} · ${hourMinute(start)} – ${hourMinute(end)}',
        startTime: from - clipPadding,
        actions: [
          IconButton(
            tooltip: 'Exporter vers Frigate',
            icon: const Icon(Icons.save_alt),
            onPressed: () => exportRange(context, server, camera, from, to),
          ),
        ],
        timeline: (now, seek) =>
            ActivityTimeline(server: server, camera: camera, from: from, to: to, now: now, onSeek: seek),
        // shortcut: une heure par lecture ; /vod refuse les plages trop longues (≈ 3 h, cf. Tender).
        url: reviewClipUrl(serverId: server.id, camera: camera, startTime: from, endTime: to),
      ),
    ),
  );
}
