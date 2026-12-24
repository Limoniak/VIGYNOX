import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'actions.dart' show confirmAction;
import 'review.dart' show hourMinute;
import 'servers.dart';
import 'src/rust/api/core.dart';
import 'src/rust/api/push.dart';
import 'ui.dart';

/// Alertes réveillées par Google : inscription de chaque serveur, redémarrage de Frigate, essai.
class PushScreen extends StatefulWidget {
  const PushScreen({super.key, required this.servers});
  final List<ServerView> servers;

  @override
  State<PushScreen> createState() => _PushScreenState();
}

class _PushScreenState extends State<PushScreen> {
  List<PushView>? _states;
  bool _late = false; // ni jeton ni erreur
  int? _testing;
  late final Timer _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  Timer? _patience;

  @override
  void initState() {
    super.initState();
    _poll;
    _sync();
  }

  @override
  void dispose() {
    _poll.cancel();
    _patience?.cancel();
    super.dispose();
  }

  void _sync() {
    _patience?.cancel();
    _patience = Timer(const Duration(seconds: 45), () => mounted ? setState(() => _late = true) : null);
    setState(() => _late = false);
    platform.invokeMethod('pushSync');
    _refresh();
  }

  Future<void> _refresh() async {
    if (!mounted || !appVisible) return;
    try {
      final s = await pushStates();
      if (mounted) setState(() => _states = s);
    } catch (_) {} // core pas encore prêt
  }

  Future<void> _restart(int id) async {
    final ok = await confirmAction(
      context,
      'Redémarrer Frigate ?',
      'L\'enregistrement et la détection s\'arrêtent une minute environ. Si Frigate ne revient pas seul, relancez son '
          'conteneur.',
      action: 'Redémarrer',
    );
    if (!ok || !mounted) return;
    try {
      await restartFrigate(serverId: id);
      if (mounted) say(context, 'Redémarrage demandé. Attendez une minute, puis touchez « Essayer ».');
    } catch (e) {
      if (mounted) say(context, describeError(e));
    }
  }

  Future<void> _test(PushView before) async {
    setState(() => _testing = before.serverId);
    var woken = false;
    try {
      await pushTest(serverId: before.serverId);
      for (var i = 0; i < 20 && mounted && !woken; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        await _refresh();
        woken = _states?.any((s) => s.serverId == before.serverId && s.last > before.last) ?? false;
      }
      if (!woken) {
        await pushDiagnose(serverId: before.serverId);
        await _refresh();
      }
      if (mounted) say(context, woken ? 'Google réveille bien ce téléphone.' : 'Rien reçu. La cause est affichée.');
    } catch (e) {
      if (mounted) say(context, describeError(e));
    }
    if (mounted) setState(() => _testing = null);
  }

  @override
  Widget build(BuildContext context) {
    final states = _states;
    return Scaffold(
      appBar: AppBar(title: const Text('Alertes par Google')),
      body: states == null
          ? const Loading()
          : ListView(
              padding: pagePadding,
              children: [
                const Notice(
                  'Écran éteint, l\'app se déconnecte. Quand Frigate voit une alerte, Google réveille le téléphone, qui la '
                  'lit chez vous. Google sait quand une alerte arrive, jamais ce qu\'elle contient.',
                  icon: Icons.lock_outline,
                ),
                for (final s in states) _server(s),
                const SectionTitle('Dans Frigate'),
                const SettingsCard(
                  children: [
                    ListTile(
                      leading: Icon(Icons.notifications_active_outlined),
                      title: Text('Paramètres › Notifications'),
                      subtitle: Text(
                        'Activez-les pour toutes les caméras et indiquez une adresse e-mail. Google la reçoit.',
                      ),
                    ),
                    ListTile(
                      leading: Icon(Icons.schedule),
                      title: Text('Lecture de secours'),
                      subtitle: Text(
                        'Frigate n\'envoie que les alertes, pas les détections ni les alertes très rapprochées. '
                        'L\'app les lit toutes les 15 min environ.',
                      ),
                    ),
                  ],
                ),
              ],
            ),
    );
  }

  Widget _server(PushView s) {
    final c = Theme.of(context).colorScheme;
    final failed = s.error != null || (!s.registered && _late);
    final (icon, text) = switch (s) {
      PushView(ok: true) => (
        Icons.check_circle_outline,
        'Prêt. Dernier réveil à ${hourMinute(DateTime.fromMillisecondsSinceEpoch((s.last * 1000).round()))}.',
      ),
      PushView(:final error?) => (Icons.error_outline, error),
      PushView(registered: true, last: > 0) => (
        Icons.sync_problem,
        'Une alerte est arrivée sans réveil. L\'app lit les alertes chaque minute, jusqu\'au prochain réveil réussi.',
      ),
      PushView(registered: true) => (
        Icons.restart_alt,
        'Téléphone inscrit. Redémarrez Frigate pour qu\'il le prenne en compte, puis essayez. '
            'D\'ici là, l\'app lit les alertes chaque minute.',
      ),
      _ when _late => (Icons.error_outline, 'Pas de réponse. Vérifiez la connexion, puis réessayez.'),
      _ => (Icons.hourglass_empty, 'Inscription en cours…'),
    };
    return SettingsCard(
      children: [
        ListTile(
          leading: Icon(icon, color: failed ? c.error : c.primary),
          title: Text(widget.servers.where((x) => x.id == s.serverId).firstOrNull?.name ?? 'Serveur'),
          subtitle: Text(text),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              if (failed) TextButton(onPressed: _sync, child: const Text('Réessayer')),
              if (s.registered && !s.ok)
                TextButton(onPressed: () => _restart(s.serverId), child: const Text('Redémarrer Frigate')),
              if (s.registered)
                FilledButton.tonal(
                  onPressed: _testing == null ? () => _test(s) : null,
                  child: Text(_testing == s.serverId ? 'Essai…' : 'Essayer'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
