import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'src/rust/api/core.dart';
import 'src/rust/api/motion.dart';
import 'src/rust/api/browse.dart' show labelName;
import 'ui.dart';

const _layers = {
  'bbox': 'Cadres',
  'zones': 'Zones',
  'mask': 'Masques',
  'motion': 'Mouvement',
  'regions': 'Régions',
  'paths': 'Trajets',
  'timestamp': 'Horodatage',
};

/// Vue debug : dernière image avec les calques de Frigate, rafraîchie chaque seconde,
/// et les objets suivis en ce moment.
class DebugScreen extends StatefulWidget {
  const DebugScreen({super.key, required this.server, required this.camera});
  final ServerView server;
  final CameraView camera;

  @override
  State<DebugScreen> createState() => _DebugScreenState();
}

class _DebugScreenState extends State<DebugScreen> {
  final _on = <String>{'bbox', 'zones', 'motion'};
  int _tick = 0;
  NetworkImage? _image;
  CameraActivityView? _activity;
  Object? _error;
  late final Timer _frames = Timer.periodic(const Duration(seconds: 1), (_) {
    if (mounted && appVisible) setState(() => _tick++);
  });
  late final Timer _objects = Timer.periodic(const Duration(seconds: 3), (_) => appVisible ? _loadActivity() : null);
  bool _loadingActivity = false;

  @override
  void initState() {
    super.initState();
    _frames;
    _objects;
    _loadActivity();
  }

  @override
  void dispose() {
    _frames.cancel();
    _objects.cancel();
    _image?.evict();
    super.dispose();
  }

  Future<void> _loadActivity() async {
    if (_loadingActivity) return;
    _loadingActivity = true;
    try {
      final a = await cameraActivity(serverId: widget.server.id, camera: widget.camera.name);
      if (mounted) {
        setState(() {
          _activity = a;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      _loadingActivity = false;
    }
  }

  ImageProvider _frame() {
    final url = debugFrameUrl(
      serverId: widget.server.id,
      camera: widget.camera.name,
      layers: _on.toList(),
      height: 720,
      tick: _tick,
    );
    if (_image?.url != url) {
      _image?.evict(); // une seule image en mémoire
      _image = NetworkImage(url);
    }
    return _image!;
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final activity = _activity;
    return Scaffold(
      appBar: AppBar(title: Text('Debug · ${widget.camera.label}')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            FitImage(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: InteractiveViewer(
                  maxScale: 6,
                  child: Image(
                    image: _frame(),
                    gaplessPlayback: true,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) =>
                        const SizedBox(height: 200, child: Center(child: Text('Image indisponible'))),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final e in _layers.entries)
                  FilterChip(
                    label: Text(e.value),
                    selected: _on.contains(e.key),
                    onSelected: (v) => setState(() => v ? _on.add(e.key) : _on.remove(e.key)),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: Text('Objets suivis', style: text.titleMedium)),
                if (activity != null)
                  Chip(
                    avatar: Icon(activity.motion ? Icons.directions_run : Icons.pause_circle_outline, size: 18),
                    label: Text(activity.motion ? 'Mouvement' : 'Calme'),
                  ),
              ],
            ),
            if (_error != null) Text(describeError(_error!)),
            if (activity != null && activity.objects.isEmpty) const Text('Aucun objet en ce moment.'),
            for (final o in activity?.objects ?? <LiveObject>[])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(o.stationary ? Icons.local_parking : Icons.directions_walk),
                title: Text(
                  o.subLabel == null ? labelName(label: o.label) : '${labelName(label: o.label)} (${o.subLabel})',
                ),
                subtitle: Text(
                  [
                    if (o.score != null) '${(o.score! * 100).round()} %',
                    o.stationary ? 'immobile' : 'en mouvement',
                    if (o.zones.isNotEmpty) o.zones.join(', '),
                  ].join(' · '),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
