import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'config_editor.dart';
import 'src/rust/api/control.dart';

import 'servers.dart' show describeError;
import 'src/rust/api/core.dart';

/// « 3 j 4 h », « 5 h 12 min », « 8 min ».
String uptimeLabel(int secs) {
  final d = secs ~/ 86400, h = secs % 86400 ~/ 3600, m = secs % 3600 ~/ 60;
  if (d > 0) return '$d j $h h';
  if (h > 0) return '$h h ${m.toString().padLeft(2, '0')} min';
  return '$m min';
}

/// Mio → « 512 Mo », « 1,5 Go », « 2,3 To ».
String sizeLabel(double mb) {
  String fr(double v) => v.toStringAsFixed(1).replaceAll('.', ',');
  if (mb >= 1024 * 1024) return '${fr(mb / (1024 * 1024))} To';
  if (mb >= 1024) return '${fr(mb / 1024)} Go';
  return '${mb.round()} Mo';
}

/// État du serveur Frigate : caméras, détecteurs, stockage. Lecture seule.
class HealthScreen extends StatefulWidget {
  const HealthScreen({super.key, required this.visible, required this.server, required this.title});
  final bool visible;
  final ServerView? server;
  final Widget title;

  @override
  State<HealthScreen> createState() => _HealthScreenState();
}

class _HealthScreenState extends State<HealthScreen> {
  Future<HealthView>? _health;
  late final Timer _timer = Timer.periodic(const Duration(seconds: 15), (_) {
    if (widget.visible && mounted) setState(_load);
  });

  @override
  void initState() {
    super.initState();
    _timer;
    _load();
  }

  @override
  void didUpdateWidget(HealthScreen old) {
    super.didUpdateWidget(old);
    if (widget.server?.id != old.server?.id || (widget.visible && !old.visible)) _load();
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  void _load() {
    final s = widget.server;
    _health = s == null ? null : serverHealth(serverId: s.id);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: widget.title,
        actions: [
          if (widget.server != null)
            IconButton(
              tooltip: 'Configuration de Frigate',
              icon: const Icon(Icons.code),
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute(builder: (_) => ConfigEditorScreen(server: widget.server!))),
            ),
          if (widget.server != null)
            IconButton(
              tooltip: 'Redémarrer Frigate',
              icon: const Icon(Icons.restart_alt),
              onPressed: () async {
                final server = widget.server!;
                if (!await confirmAction(
                  context,
                  'Redémarrer Frigate ?',
                  'Les caméras et les enregistrements s\'arrêtent pendant le redémarrage (environ une minute).',
                  action: 'Redémarrer',
                )) {
                  return;
                }
                if (!context.mounted) return;
                await runAction(context, () => restartFrigate(serverId: server.id), 'Redémarrage demandé');
              },
            ),
        ],
      ),
      body: widget.server == null
          ? const Center(child: Text('Ajoutez un serveur dans l\'onglet Serveurs.'))
          : FutureBuilder(
              future: _health,
              builder: (context, snap) {
                final Widget child;
                if (snap.hasError) {
                  child = ListView(
                    children: [
                      const SizedBox(height: 120),
                      Center(child: Text(describeError(snap.error!))),
                    ],
                  );
                } else if (snap.data == null) {
                  child = const Center(child: CircularProgressIndicator());
                } else {
                  child = _content(snap.data!);
                }
                return RefreshIndicator(onRefresh: () async => setState(_load), child: child);
              },
            ),
    );
  }

  Widget _content(HealthView h) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final offline = h.cameras.where((c) => !c.online).toList();
    Widget section(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
      child: Text(t, style: text.titleSmall),
    );
    Widget card(List<Widget> children) => Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(children: children),
      ),
    );
    Widget warning(IconData icon, String message) => Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: colors.errorContainer,
      child: ListTile(
        leading: Icon(icon, color: colors.onErrorContainer),
        title: Text(message, style: TextStyle(color: colors.onErrorContainer)),
      ),
    );

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (offline.isNotEmpty)
          warning(Icons.videocam_off_outlined, 'Hors ligne : ${offline.map((c) => c.name).join(', ')}'),
        if (h.retentionUnmet)
          warning(
            Icons.sd_card_alert_outlined,
            'Le stockage ne permet pas de garder les enregistrements aussi longtemps que prévu.',
          ),
        card([
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text('Frigate ${h.version}'),
            subtitle: Text('En service depuis ${uptimeLabel(h.uptimeSecs.toInt())}'),
          ),
          if (h.updateAvailable != null)
            ListTile(
              leading: Icon(Icons.system_update_alt, color: colors.primary),
              title: Text('Version ${h.updateAvailable} disponible'),
            ),
        ]),
        section('Caméras'),
        card([
          for (final c in h.cameras)
            ListTile(
              dense: true,
              leading: Icon(
                c.online ? Icons.videocam_outlined : Icons.videocam_off_outlined,
                color: c.online ? colors.primary : colors.error,
              ),
              title: Text(c.name),
              subtitle: Text(
                c.online
                    ? '${c.cameraFps.toStringAsFixed(1)} i/s · détection ${c.detectionFps.toStringAsFixed(1)} i/s'
                    : 'aucune image reçue',
              ),
            ),
        ]),
        if (h.detectors.isNotEmpty) ...[
          section('Détecteurs'),
          card([
            for (final d in h.detectors)
              ListTile(
                dense: true,
                leading: const Icon(Icons.memory),
                title: Text(d.name),
                subtitle: Text('${d.inferenceMs.toStringAsFixed(1)} ms par analyse'),
              ),
          ]),
        ],
        if (h.storage.isNotEmpty) ...[
          section('Stockage'),
          card([
            for (final s in h.storage)
              ListTile(
                dense: true,
                leading: const Icon(Icons.storage),
                title: Text(s.path),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: (s.usedMb / s.totalMb).clamp(0, 1),
                      borderRadius: BorderRadius.circular(4),
                      semanticsLabel: 'Espace utilisé',
                    ),
                    const SizedBox(height: 4),
                    Text('${sizeLabel(s.usedMb)} utilisés sur ${sizeLabel(s.totalMb)}'),
                  ],
                ),
              ),
          ]),
        ],
      ],
    );
  }
}
