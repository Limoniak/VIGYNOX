import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'config_editor.dart';
import 'logs.dart';
import 'review.dart' show decimal;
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
  const fr = decimal;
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
  // Null tant que rien n'est chargé ou si le compte n'y a pas droit (admin seulement).
  StatsHistory? _history;
  List<CameraStorage>? _perCamera; // idem : admin seulement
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
    if (widget.server?.id != old.server?.id) _history = _perCamera = null;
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
    if (s == null) return;
    statsHistory(serverId: s.id).then(
      (h) {
        if (mounted && widget.server?.id == s.id) setState(() => _history = h);
      },
      onError: (_) {
        if (mounted) setState(() => _history = null);
      },
    );
    cameraStorage(serverId: s.id).then(
      (c) {
        if (mounted && widget.server?.id == s.id) setState(() => _perCamera = c);
      },
      onError: (_) {
        if (mounted) setState(() => _perCamera = null);
      },
    );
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
              tooltip: 'Journaux',
              icon: const Icon(Icons.receipt_long_outlined),
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => LogsScreen(server: widget.server!))),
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
    final offline = h.cameras.where((c) => !c.online && !c.disabled).toList();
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
        if (_history case final hist? when hist.times.length >= 2) ...[
          section('Historique (${((hist.times.last - hist.times.first) / 60).round()} min)'),
          card([
            _Curve(label: 'Processeur', unit: '%', values: hist.cpu, color: colors.primary, max: 100),
            _Curve(label: 'Mémoire', unit: '%', values: hist.mem, color: colors.tertiary, max: 100),
            for (final d in hist.detectors)
              _Curve(label: d.name, unit: 'ms', values: d.inferenceMs, color: colors.secondary),
          ]),
        ],
        section('Caméras'),
        card([
          for (final c in h.cameras)
            ListTile(
              dense: true,
              leading: Icon(
                c.online ? Icons.videocam_outlined : Icons.videocam_off_outlined,
                color: c.online
                    ? colors.primary
                    : c.disabled
                    ? colors.outline
                    : colors.error,
              ),
              title: Text(c.name),
              subtitle: Text(
                c.online
                    ? [
                        '${decimal(c.cameraFps)} i/s',
                        'détection ${decimal(c.detectionFps)} i/s',
                        if (c.skippedFps > 0) '${decimal(c.skippedFps)} i/s sautées (détecteur saturé)',
                      ].join(' · ')
                    : c.disabled
                    ? 'désactivée'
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
                subtitle: Text('${decimal(d.inferenceMs)} ms par analyse'),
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
            if (_perCamera case final cams? when cams.any((c) => c.usedMb > 0))
              for (final c in cams.where((c) => c.usedMb > 0))
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.videocam_outlined),
                  title: Text(c.name),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: (c.percent / 100).clamp(0, 1),
                        borderRadius: BorderRadius.circular(4),
                        semanticsLabel: 'Part du disque',
                      ),
                      const SizedBox(height: 4),
                      Text('${sizeLabel(c.usedMb)} · ${sizeLabel(c.bandwidthMbH)} par heure'),
                    ],
                  ),
                ),
          ]),
        ],
      ],
    );
  }
}

/// Une petite courbe avec sa dernière valeur.
class _Curve extends StatelessWidget {
  const _Curve({required this.label, required this.unit, required this.values, required this.color, this.max});
  final String label, unit;
  final List<double> values;
  final Color color;
  final double? max;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final last = values.isEmpty ? 0.0 : values.last;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: text.bodyMedium)),
              Text('${decimal(last)} $unit', style: text.labelLarge?.copyWith(color: color)),
            ],
          ),
          const SizedBox(height: 4),
          Semantics(
            label: '$label : ${decimal(last)} $unit',
            child: SizedBox(
              height: 40,
              width: double.infinity,
              child: CustomPaint(painter: _CurvePainter(values, color, max)),
            ),
          ),
        ],
      ),
    );
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter(this.values, this.color, this.max);
  final List<double> values;
  final Color color;
  final double? max;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    var top = max ?? values.reduce((a, b) => a > b ? a : b) * 1.2;
    if (top <= 0) top = 1;
    final dx = size.width / (values.length - 1);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final y = size.height * (1 - (values[i] / top).clamp(0.0, 1.0));
      i == 0 ? path.moveTo(0, y) : path.lineTo(i * dx, y);
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.15));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_CurvePainter old) => old.values != values || old.color != color || old.max != max;
}
