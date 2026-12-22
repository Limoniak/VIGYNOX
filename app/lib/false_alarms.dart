import 'package:material_ui/material_ui.dart';

import 'actions.dart' show confirmAction, runAction;
import 'servers.dart' show camLabel;
import 'src/rust/api/alerts.dart';
import 'src/rust/api/browse.dart' show labelName;
import 'src/rust/api/core.dart';
import 'ui.dart';

String _percent(double v) => '${(v * 100).round()} %';

/// Ce que coûterait le réglage, en clair. [real] : vraies détections comparées.
String lossLabel(double loss, int real) => real == 0
    ? 'Aucune vraie détection récente pour comparer : surveillez le résultat.'
    : loss == 0
    ? 'N\'aurait écarté aucune des $real vraies détections récentes.'
    : 'Aurait aussi écarté ${_percent(loss)} des $real vraies détections récentes.';

/// Conseils contre les fausses alertes : d'après celles signalées, puis les réglages de Frigate à connaître.
class FalseAlarmsScreen extends StatefulWidget {
  const FalseAlarmsScreen({super.key, required this.servers});
  final List<ServerView> servers;

  @override
  State<FalseAlarmsScreen> createState() => _FalseAlarmsScreenState();
}

class _FalseAlarmsScreenState extends State<FalseAlarmsScreen> {
  late ServerView _server = widget.servers.first;
  late Future<FalseAlarmAdvice> _advice = falseAlarmAdvice(serverId: _server.id);

  void _reload() => setState(() {
    _advice = falseAlarmAdvice(serverId: _server.id);
  });

  /// Tout réglage change Frigate pour tout le monde : confirmé, puis relu.
  Future<void> _apply(String title, String body, Future<void> Function() action, String done) async {
    if (!await confirmAction(
      context,
      title,
      '$body\n\nLe réglage est écrit dans la configuration de Frigate et appliqué aussitôt.',
      action: 'Appliquer',
    )) {
      return;
    }
    if (!mounted) return;
    if (await runAction(context, action, done) && mounted) _reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Fausses alertes')),
    body: SafeArea(
      top: false,
      child: FutureBuilder(
        future: _advice,
        builder: (context, snap) => RefreshIndicator(
          onRefresh: () async => _reload(),
          child: ListView(
            padding: pagePadding,
            children: [
              if (widget.servers.length > 1)
                SettingsCard(
                  children: [
                    ChoiceTile(
                      icon: Icons.dns_outlined,
                      title: 'Serveur',
                      value: _server.id,
                      choices: {for (final s in widget.servers) s.id: s.name},
                      onChanged: (id) {
                        _server = widget.servers.firstWhere((s) => s.id == id);
                        _reload();
                      },
                    ),
                  ],
                ),
              ...switch (snap) {
                AsyncSnapshot(hasError: true) => [ErrorView(snap.error!, onRetry: _reload)],
                AsyncSnapshot(connectionState: ConnectionState.done, :final data?) => _content(data),
                _ => [const Padding(padding: EdgeInsets.all(48), child: Loading())],
              },
              const SectionTitle('Les bons réflexes'),
              const _Guide(),
            ],
          ),
        ),
      ),
    ),
  );

  List<Widget> _content(FalseAlarmAdvice advice) => [
    if (advice.items.isEmpty)
      const Notice(
        'Touchez « Ce n\'était rien » sur une fausse alerte, dans sa notification ou dans son clip (menu ⋮). '
        'À partir de deux ou trois, des réglages précis sont proposés ici.',
        icon: Icons.thumb_down_outlined,
      )
    else
      const SectionTitle('D\'après vos signalements'),
    for (final a in advice.items) _item(a),
    if (advice.zoneless.isNotEmpty) ...[
      const SectionTitle('Zones pas encore utilisées pour les alertes'),
      for (final z in advice.zoneless) _zones(z),
    ],
  ];

  Widget _item(AdviceView a) {
    final label = labelName(label: a.label);
    final where = camLabel(a.camera);
    final threshold = a.threshold, spot = a.spot;
    return SettingsCard(
      children: [
        ListTile(
          leading: const Icon(Icons.report_gmailerrorred_outlined),
          title: Text('$where : $label'),
          subtitle: Text(
            '${a.falseCount} détection${a.falseCount > 1 ? 's' : ''} signalée${a.falseCount > 1 ? 's' : ''}'
            '${a.falseMax == null ? '' : ', score jusqu\'à ${_percent(a.falseMax!)}'}. '
            'Seuil actuel : ${_percent(a.currentThreshold)}.',
          ),
          trailing: IconButton(
            tooltip: 'Oublier ces signalements',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              final ok = await runAction(
                context,
                () => forgetFalseAlarms(serverId: _server.id, camera: a.camera, label: a.label),
                'Signalements oubliés',
              );
              if (ok && mounted) _reload();
            },
          ),
        ),
        if (threshold != null)
          _Fix(
            title: 'Relever le seuil à ${_percent(threshold)}',
            text: lossLabel(a.thresholdLoss, a.realCount),
            onApply: () => _apply(
              'Relever le seuil ?',
              '« $where » ne signalera plus « $label » en dessous de ${_percent(threshold)} de score.',
              () => setObjectThreshold(serverId: _server.id, camera: a.camera, label: a.label, threshold: threshold),
              'Seuil relevé',
            ),
          ),
        if (spot != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: _Spot(
              url: snapshotUrl(serverId: _server.id, camera: a.camera, height: 360),
              spot: spot,
            ),
          ),
          _Fix(
            title: 'Ignorer « $label » à cet endroit',
            text: 'Vos fausses alertes s\'y répètent. ${lossLabel(a.spotLoss, a.realCount)}',
            onApply: () => _apply(
              'Masquer cet endroit ?',
              'Un objet « $label » dont les pieds sont dans le cadre sera ignoré par « $where ». '
                  'Les autres objets restent détectés.',
              () => addObjectMask(serverId: _server.id, camera: a.camera, label: a.label, spot: spot),
              'Endroit masqué pour « $label »',
            ),
          ),
        ],
        if (threshold == null && spot == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              a.falseCount < 2
                  ? 'Signalez-en d\'autres pour obtenir un conseil fiable.'
                  : 'Elles ressemblent trop aux vraies détections pour un seuil, et ne se répètent pas au même endroit : '
                        'exigez plutôt une zone, ou une présence minimale dans vos règles.',
            ),
          ),
      ],
    );
  }

  Widget _zones(ZonelessCamera z) => SettingsCard(
    children: [
      _Fix(
        title: camLabel(z.camera),
        text: 'Alerte partout dans l\'image, même dans la rue. N\'alerter que dans : ${z.zones.join(', ')}.',
        onApply: () async {
          final zones = await showDialog<List<String>>(
            context: context,
            builder: (_) => _ZonesDialog(zones: z.zones),
          );
          if (zones == null || !mounted) return;
          await _apply(
            'Exiger ces zones ?',
            '« ${camLabel(z.camera)} » n\'alertera plus que pour un objet entré dans : ${zones.join(', ')}. '
                'Le reste devient une simple détection.',
            () => setAlertZones(serverId: _server.id, camera: z.camera, zones: zones),
            'Zones exigées',
          );
        },
      ),
    ],
  );
}

/// Réglage proposé, son effet, et « Appliquer ».
class _Fix extends StatelessWidget {
  const _Fix({required this.title, required this.text, required this.onApply});
  final String title, text;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(Icons.auto_fix_high, color: Theme.of(context).colorScheme.primary),
    title: Text(title),
    subtitle: Text(text),
    trailing: FilledButton.tonal(onPressed: onApply, child: const Text('Appliquer')),
  );
}

/// Image de la caméra avec l'endroit des fausses alertes encadré.
class _Spot extends StatelessWidget {
  const _Spot({required this.url, required this.spot});
  final String url;
  final List<double> spot;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: Stack(
      children: [
        Image.network(
          url,
          width: double.infinity,
          fit: BoxFit.fitWidth,
          semanticLabel: 'Endroit des fausses alertes',
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
        Positioned.fill(
          child: LayoutBuilder(
            builder: (_, box) => Stack(
              children: [
                Positioned(
                  left: spot[0] * box.maxWidth,
                  top: spot[1] * box.maxHeight,
                  width: (spot[2] - spot[0]) * box.maxWidth,
                  height: (spot[3] - spot[1]) * box.maxHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.redAccent.withValues(alpha: 0.25),
                      border: Border.all(color: Colors.redAccent, width: 3),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _ZonesDialog extends StatefulWidget {
  const _ZonesDialog({required this.zones});
  final List<String> zones;

  @override
  State<_ZonesDialog> createState() => _ZonesDialogState();
}

class _ZonesDialogState extends State<_ZonesDialog> {
  late final _chosen = {...widget.zones};

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Zones qui déclenchent une alerte'),
    content: Wrap(
      spacing: 8,
      children: [
        for (final z in widget.zones)
          FilterChip(
            label: Text(z),
            selected: _chosen.contains(z),
            onSelected: (on) => setState(() => on ? _chosen.add(z) : _chosen.remove(z)),
          ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
      FilledButton(
        onPressed: _chosen.isEmpty ? null : () => Navigator.pop(context, _chosen.toList()),
        child: const Text('Continuer'),
      ),
    ],
  );
}

/// Ce que l'app ne peut pas deviner : à régler dans Frigate ou sur la caméra.
class _Guide extends StatelessWidget {
  const _Guide();

  static const _tips = [
    (
      'Une branche, une ombre ou une statue prise pour une personne',
      'C\'est toujours au même endroit : signalez deux ou trois alertes, puis masquez l\'endroit pour cet objet seulement. '
          'N\'utilisez pas un masque de mouvement pour cela : il rend Frigate aveugle à cet endroit pour tous les objets.',
    ),
    (
      'Alertes pour les passants ou les voitures de la rue',
      'Dessinez une zone sur votre terrain (Frigate › Réglages › Masques et zones), puis exigez-la pour les alertes. '
          'Un objet compte dans la zone quand ses pieds y sont, pas sa tête.',
    ),
    (
      'Objet trop petit ou trop grand pour être vrai',
      'Dans Frigate, ouvrez la vue debug d\'un vrai objet et notez son aire, puis réglez « min_area » et « max_area » '
          'de cet objet. Un chat pris pour une personne disparaît ainsi.',
    ),
    (
      'Alertes la nuit : insectes, toiles d\'araignée, pluie',
      'Les infrarouges de la caméra éclairent ce qui passe juste devant. Nettoyez la vitre, éloignez la caméra des murs, '
          'ou ajoutez une lampe infrarouge séparée et coupez celle de la caméra.',
    ),
    (
      'Voiture garée signalée sans arrêt',
      'Frigate cesse de suivre un objet immobile. S\'il recommence, relevez « detect › stationary › threshold », '
          'ou retirez « voiture » des objets suivis de cette caméra.',
    ),
    (
      'Horloge ou texte incrusté dans l\'image',
      'Masquez-les avec un masque de mouvement : ils changent chaque seconde et réveillent le détecteur pour rien.',
    ),
    (
      'Vous rentrez chez vous et l\'app vous alerte',
      'Donnez un nom à votre visage (Explore › Visages), puis activez « Ignorer les personnes reconnues » dans la règle. '
          'Ou coupez la règle en mode Maison.',
    ),
    (
      'Toujours trop d\'erreurs',
      'Vérifiez la résolution de détection (720p suffit si l\'objet y fait au moins 50 pixels) et l\'angle : une caméra '
          'très plongeante trompe le modèle. Le modèle Frigate+, entraîné sur vos images, est le remède le plus efficace.',
    ),
  ];

  @override
  Widget build(BuildContext context) => SettingsCard(
    children: [
      for (final (title, text) in _tips)
        ExpansionTile(
          shape: const Border(),
          title: Text(title),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [Text(text)],
        ),
    ],
  );
}
