import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'src/rust/api/control.dart';
import 'src/rust/api/core.dart';
import 'ui.dart';

const _switchLabels = {
  'enabled': ('Caméra active', Icons.power_settings_new),
  'detect': ('Détection', Icons.center_focus_strong),
  'recordings': ('Enregistrement', Icons.fiber_manual_record_outlined),
  'snapshots': ('Captures', Icons.photo_camera_outlined),
  'audio': ('Détection audio', Icons.graphic_eq),
  'review_alerts': ('Alertes', Icons.notifications_active_outlined),
  'review_detections': ('Détections (review)', Icons.visibility_outlined),
  'ptz_autotracker': ('Suivi automatique PTZ', Icons.track_changes),
};

/// Feuille des bascules Frigate d'une caméra. Chaque changement part tout de suite.
Future<void> showCameraSwitches(BuildContext context, ServerView server, CameraView camera) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _SwitchesSheet(server: server, camera: camera),
);

class _SwitchesSheet extends StatefulWidget {
  const _SwitchesSheet({required this.server, required this.camera});
  final ServerView server;
  final CameraView camera;

  @override
  State<_SwitchesSheet> createState() => _SwitchesSheetState();
}

class _SwitchesSheetState extends State<_SwitchesSheet> {
  List<SwitchView>? _switches;
  Object? _error;
  final _busy = <String>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await cameraSwitches(serverId: widget.server.id, camera: widget.camera.name);
      if (mounted) {
        setState(() {
          _switches = s;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _set(SwitchView s, bool on) async {
    setState(() => _busy.add(s.command));
    final ok = await runAction(
      context,
      () => setSwitch(serverId: widget.server.id, camera: widget.camera.name, command: s.command, enabled: on),
      '${_switchLabels[s.command]?.$1 ?? s.command} : ${on ? 'activé' : 'désactivé'}',
    );
    // Relit l'état réel : Frigate peut refuser (rôle) ou ajuster (caméra désactivée).
    if (ok) await Future.delayed(const Duration(milliseconds: 800));
    await _load();
    if (mounted) setState(() => _busy.remove(s.command));
  }

  @override
  Widget build(BuildContext context) {
    final list = _switches;
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Réglages · ${widget.camera.label}', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          if (_error != null)
            Padding(padding: const EdgeInsets.all(24), child: Text(describeError(_error!)))
          else if (list == null)
            const Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())
          else if (list.isEmpty)
            const Padding(padding: EdgeInsets.all(24), child: Text('Aucun réglage reçu de Frigate.'))
          else
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final s in list)
                    SwitchListTile(
                      secondary: Icon(_switchLabels[s.command]?.$2 ?? Icons.toggle_on_outlined),
                      title: Text(_switchLabels[s.command]?.$1 ?? s.command),
                      value: s.enabled,
                      onChanged: _busy.contains(s.command) ? null : (v) => _set(s, v),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// Croix PTZ : maintenir pour bouger, relâcher arrête. Zoom et presets si la caméra les a.
class PtzPad extends StatelessWidget {
  const PtzPad({super.key, required this.server, required this.camera, required this.info});
  final ServerView server;
  final CameraView camera;
  final PtzInfo info;

  void _send(BuildContext context, String command) {
    ptz(serverId: server.id, camera: camera.name, command: command).catchError((Object e) {
      if (context.mounted) say(context, describeError(e));
    });
  }

  Widget _hold(BuildContext context, IconData icon, String command, String label) => Semantics(
    button: true,
    label: label,
    child: GestureDetector(
      onTapDown: (_) => _send(context, command),
      onTapUp: (_) => _send(context, 'STOP'),
      onTapCancel: () => _send(context, 'STOP'),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(icon, color: Colors.white, size: 32),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final pt = info.features.contains('pt');
    final zoom = info.features.contains('zoom');
    return DecoratedBox(
      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (pt) ...[
              _hold(context, Icons.keyboard_arrow_up, 'MOVE_UP', 'Haut'),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _hold(context, Icons.keyboard_arrow_left, 'MOVE_LEFT', 'Gauche'),
                  const SizedBox(width: 40),
                  _hold(context, Icons.keyboard_arrow_right, 'MOVE_RIGHT', 'Droite'),
                ],
              ),
              _hold(context, Icons.keyboard_arrow_down, 'MOVE_DOWN', 'Bas'),
            ],
            if (zoom)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _hold(context, Icons.zoom_out, 'ZOOM_OUT', 'Dézoomer'),
                  _hold(context, Icons.zoom_in, 'ZOOM_IN', 'Zoomer'),
                ],
              ),
            if (info.presets.isNotEmpty)
              PopupMenuButton<String>(
                tooltip: 'Presets',
                icon: const Icon(Icons.bookmarks_outlined, color: Colors.white),
                onSelected: (p) => _send(context, 'preset_$p'),
                itemBuilder: (_) => [for (final p in info.presets) PopupMenuItem(value: p, child: Text(p))],
              ),
          ],
        ),
      ),
    );
  }
}
