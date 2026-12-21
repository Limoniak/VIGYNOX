import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64;
import 'package:material_ui/material_ui.dart';

import 'pair.dart';
import 'tv.dart';
import 'brand.dart';
import 'lock.dart';
import 'review.dart' show hourMinute;
import 'rules.dart';
import 'sso.dart';
import 'src/rust/api/core.dart';

const platform = MethodChannel('frigate/platform');

/// Version de l'APK (« 0.1.0 »), lue au démarrage.
String appVersion = '';

/// Choix d'affichage gardés entre deux lancements (serveur, groupe de caméras). Lus au démarrage.
final uiPrefs = <String, String>{};

/// Noms d'affichage des caméras (`friendly_name` de Frigate), pour les écrans qui n'ont que le nom.
// shortcut: une seule table pour tous les serveurs, une caméra de même nom sur deux serveurs prend le dernier libellé lu.
final cameraLabels = <String, String>{};

String camLabel(String name) => cameraLabels[name] ?? name;

List<CameraView> rememberLabels(List<CameraView> cams) {
  for (final c in cams) {
    cameraLabels[c.name] = c.label;
  }
  return cams;
}

/// Thème choisi dans les préférences ; « système » par défaut.
final themeMode = ValueNotifier<ThemeMode>(ThemeMode.system);

ThemeMode themeFromPref(String? v) => switch (v) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

void savePref(String key, String? value) {
  value == null ? uiPrefs.remove(key) : uiPrefs[key] = value;
  platform.invokeMethod('setPref', {'key': key, 'value': value});
}

String describeError(Object e) {
  if (e is! CoreError) {
    // Détail gardé, court, pour un signalement ; la phrase d'abord.
    final detail = e.toString().split('\n').first;
    return 'Une erreur inattendue s\'est produite. Réessayez.\nDétail : ${detail.length > 120 ? '${detail.substring(0, 120)}…' : detail}';
  }
  return switch (e.kind) {
    CoreErrorKind.authRequired => 'Connexion SSO requise (Pangolin).',
    CoreErrorKind.badCredentials => 'Identifiant ou mot de passe refusé.',
    CoreErrorKind.offline => 'Serveur injoignable.',
    CoreErrorKind.invalid => e.message,
    CoreErrorKind.other => e.message,
  };
}

/// Les serveurs ont changé (ajout, modification) : le shell relit la liste.
final serversChanged = ValueNotifier<int>(0);

/// Aucun serveur encore : accueil du premier lancement, avec l'ajout à portée de main.
/// Liste vide : la raison, et « Effacer les filtres » quand des filtres la vident.
class EmptyList extends StatelessWidget {
  const EmptyList(this.message, {super.key, this.onClear});
  final String message;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 32),
    child: Column(
      children: [
        Text(message, textAlign: TextAlign.center),
        if (onClear != null) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: onClear,
            icon: const Icon(Icons.filter_alt_off),
            label: const Text('Effacer les filtres'),
          ),
        ],
      ],
    ),
  );
}

class NoServer extends StatelessWidget {
  const NoServer({super.key});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VigynoxLogo(),
            const SizedBox(height: 16),
            Text('Bienvenue', style: text.titleLarge),
            const SizedBox(height: 8),
            const Text(
              'Ajoutez votre serveur Frigate pour voir vos caméras, vos alertes et vos enregistrements.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            if (isTv) ...[
              FilledButton.icon(
                autofocus: true,
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TvPairScreen())),
                icon: const Icon(Icons.phone_android),
                label: const Text('Configurer depuis mon téléphone'),
              ),
              const SizedBox(height: 12),
            ],
            (isTv ? OutlinedButton.icon : FilledButton.icon)(
              onPressed: () async {
                await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ServerForm()));
                serversChanged.value++;
              },
              icon: const Icon(Icons.add),
              label: Text(isTv ? 'Saisir à la télécommande' : 'Ajouter un serveur'),
            ),
          ],
        ),
      ),
    );
  }
}

class ServersScreen extends StatefulWidget {
  const ServersScreen({super.key});

  @override
  State<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends State<ServersScreen> {
  late Future<List<ServerView>> _servers = listServers();

  void _reload() => setState(() {
    _servers = listServers();
  });

  Future<void> _edit([ServerView? server]) async {
    await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => ServerForm(server: server)));
    if (mounted) _reload(); // même sans succès : le serveur a pu être enregistré avant l'échec du test
    serversChanged.value++;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Réglages'),
        actions: [
          if (isTv)
            IconButton(
              tooltip: 'Configurer depuis le téléphone',
              icon: const Icon(Icons.phone_android),
              onPressed: () async {
                await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TvPairScreen()));
                _reload();
              },
            ),
          IconButton(
            tooltip: 'À propos',
            icon: const Icon(Icons.info_outline),
            onPressed: () => showAboutDialog(
              context: context,
              applicationName: 'VIGYNOX',
              applicationIcon: const VigynoxMark(size: 48),
              applicationVersion: appVersion,
              applicationLegalese: 'Client libre pour Frigate NVR. Sans lien avec l\'équipe de Frigate.',
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _edit,
        icon: const Icon(Icons.add),
        label: const Text('Ajouter'),
      ),
      body: FutureBuilder(
        future: _servers,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text(describeError(snap.error!)));
          final list = snap.data;
          if (list == null) return const Center(child: CircularProgressIndicator());
          if (list.isEmpty) {
            return const Center(child: Text('Aucun serveur. Ajoutez votre Frigate.'));
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
            children: [
              _WatchSwitch(servers: list),
              if (isTv) const _TvPopupSwitch() else const _LockSwitch(),
              for (final s in list) _ServerCard(server: s, onTap: () => _edit(s)),
              const _Updates(),
              const _AppPrefs(),
            ],
          );
        },
      ),
    );
  }
}

/// Préférences d'affichage, gardées sur le téléphone.
class _AppPrefs extends StatefulWidget {
  const _AppPrefs();

  @override
  State<_AppPrefs> createState() => _AppPrefsState();
}

class _AppPrefsState extends State<_AppPrefs> {
  @override
  Widget build(BuildContext context) {
    const pad = EdgeInsets.symmetric(horizontal: 20);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              contentPadding: pad,
              leading: const Icon(Icons.palette_outlined),
              title: const Text('Thème'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SegmentedButton<ThemeMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: ThemeMode.system, label: Text('Système')),
                    ButtonSegment(value: ThemeMode.light, label: Text('Clair')),
                    ButtonSegment(value: ThemeMode.dark, label: Text('Sombre')),
                  ],
                  selected: {themeMode.value},
                  onSelectionChanged: (s) => setState(() {
                    themeMode.value = s.first;
                    savePref('theme', s.first == ThemeMode.system ? null : s.first.name);
                  }),
                ),
              ),
            ),
            ListTile(
              contentPadding: const EdgeInsets.only(left: 20, right: 12),
              leading: const Icon(Icons.start),
              title: const Text('Onglet à l\'ouverture'),
              trailing: DropdownButton<String>(
                value: uiPrefs['startTab'] ?? '0',
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: '0', child: Text('Live')),
                  DropdownMenuItem(value: '1', child: Text('Review')),
                  DropdownMenuItem(value: '2', child: Text('Explore')),
                ],
                onChanged: (v) => setState(() => savePref('startTab', v == '0' ? null : v)),
              ),
            ),
            SwitchListTile(
              contentPadding: pad,
              secondary: const Icon(Icons.smart_display_outlined),
              title: const Text('Vidéo en direct dans la grille'),
              subtitle: const Text('Sur données mobiles, des images rafraîchies à la place.'),
              value: uiPrefs['gridVideo'] != '0',
              onChanged: (v) => setState(() => savePref('gridVideo', v ? null : '0')),
            ),
            SwitchListTile(
              contentPadding: pad,
              secondary: const Icon(Icons.volume_up_outlined),
              title: const Text('Son du direct activé'),
              subtitle: const Text('Sinon, le son est coupé à l\'ouverture du direct.'),
              value: uiPrefs['liveSound'] == '1',
              onChanged: (v) => setState(() => savePref('liveSound', v ? '1' : null)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Surveillance en arrière-plan : service Android qui reçoit les alertes en direct.
/// Une ligne d'état de la surveillance d'un serveur.
String watchLabel(WatchStatusView s) {
  final at = hourMinute(DateTime.fromMillisecondsSinceEpoch((s.since * 1000).round()));
  return switch (s.state) {
    WatchStateDto.stopped => 'en attente du service',
    WatchStateDto.connecting => 'connexion…',
    WatchStateDto.connected => 'connecté depuis $at',
    WatchStateDto.authRequired => 'reconnexion Pangolin requise',
    WatchStateDto.failed => '${s.error ?? 'erreur'} ($at), nouvel essai automatique',
  };
}

/// Certaines TV n'ont pas l'écran d'autorisation d'Android : la donner par adb.
void showAdbHelp(BuildContext context, String op) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Autorisation à donner depuis un ordinateur'),
    content: SelectableText(
      'Cet appareil ne propose pas le réglage. Avec le débogage ADB activé, lancez :\n\n'
      'adb shell appops set io.github.limoniak.frigatemobile $op allow',
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
  ),
);

/// Mises à jour de l'app (voir Updater.kt) : autorisation à donner une fois, puis tout seul.
class _Updates extends StatefulWidget {
  const _Updates();

  @override
  State<_Updates> createState() => _UpdatesState();
}

class _UpdatesState extends State<_Updates> {
  bool _allowed = false, _silent = true, _busy = false;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _read);
    _read();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final s = await platform.invokeMapMethod<String, bool>('updateState');
    if (!mounted || s == null) return;
    setState(() {
      _allowed = s['allowed']!;
      _silent = s['silent']!;
    });
  }

  Future<void> _tap() async {
    if (!_allowed) {
      if (await platform.invokeMethod<bool>('allowUpdates') ?? false) return;
      if (mounted) showAdbHelp(context, 'REQUEST_INSTALL_PACKAGES');
      return;
    }
    setState(() => _busy = true);
    String message;
    try {
      message = switch (await platform.invokeMethod<String>('updateNow')) {
        'latest' => 'VIGYNOX est à jour.',
        'installing' => 'Installation de la nouvelle version : l\'app va se fermer.',
        _ => 'Autorisez d\'abord les mises à jour.',
      };
    } on PlatformException catch (e) {
      message = 'Mise à jour impossible : ${e.message}';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    clipBehavior: Clip.antiAlias,
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      leading: const Icon(Icons.system_update_outlined),
      title: Text(_allowed ? 'Mises à jour automatiques' : 'Activer les mises à jour automatiques'),
      subtitle: Text(
        !_allowed
            ? 'Autorisez VIGYNOX à installer ses nouvelles versions. À faire une seule fois.'
            : 'Version $appVersion. ${_silent ? 'Installées en Wi-Fi, quand l\'app est fermée.' : 'Une notification demande de confirmer.'} '
                  'Touchez pour vérifier maintenant.',
      ),
      trailing: _busy
          ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3))
          : _allowed
          ? null
          : const Icon(Icons.chevron_right),
      onTap: _busy ? null : _tap,
    ),
  );
}

/// Android TV : fenêtre d'alerte par-dessus l'image regardée. L'état suit l'autorisation Android,
/// relue au retour dans l'app.
class _TvPopupSwitch extends StatefulWidget {
  const _TvPopupSwitch();

  @override
  State<_TvPopupSwitch> createState() => _TvPopupSwitchState();
}

class _TvPopupSwitchState extends State<_TvPopupSwitch> {
  bool _on = false;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _read);
    _read();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final on = await platform.invokeMethod<bool>('overlayAllowed') ?? false;
    if (mounted) setState(() => _on = on);
  }

  Future<void> _open() async {
    if (await platform.invokeMethod<bool>('requestOverlay') ?? false) return;
    if (mounted) showAdbHelp(context, 'SYSTEM_ALERT_WINDOW');
  }

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    clipBehavior: Clip.antiAlias,
    child: SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      secondary: const Icon(Icons.tv),
      title: const Text('Alertes par-dessus l\'image'),
      subtitle: Text(
        _on
            ? 'Une petite fenêtre s\'affiche 8 s en haut à droite, même devant une autre app.'
            : 'Autorisez « Afficher par-dessus d\'autres apps » pour voir les alertes sur la télé.',
      ),
      value: _on,
      onChanged: (_) => _open(), // retrait aussi dans les réglages Android
    ),
  );
}

/// Verrou de l'app par empreinte, visage ou code du téléphone.
class _LockSwitch extends StatelessWidget {
  const _LockSwitch();

  Future<void> _set(BuildContext context, bool on) async {
    // Désactiver demande aussi d'être reconnu : sinon quiconque tient le téléphone l'enlèverait.
    if (!on && !(await platform.invokeMethod<bool>('authenticate') ?? false)) return;
    final ok = await platform.invokeMethod<bool>('setLock', on) ?? false;
    if (ok) {
      lockEnabled.value = on;
    } else if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Définissez d\'abord un code ou une empreinte dans les réglages Android.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: ValueListenableBuilder(
        valueListenable: lockEnabled,
        builder: (context, on, _) => SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          secondary: const Icon(Icons.fingerprint),
          title: const Text('Verrouiller l\'application'),
          subtitle: const Text(
            'Empreinte, visage ou code après une minute en arrière-plan. Aperçu masqué dans les apps récentes.',
          ),
          value: on,
          onChanged: (v) => _set(context, v),
        ),
      ),
    );
  }
}

class _WatchSwitch extends StatefulWidget {
  const _WatchSwitch({required this.servers});
  final List<ServerView> servers;

  @override
  State<_WatchSwitch> createState() => _WatchSwitchState();
}

class _WatchSwitchState extends State<_WatchSwitch> {
  bool? _on;
  bool _batteryFree = true; // exclu de l'optimisation de batterie d'Android
  List<WatchStatusView> _statuses = [];
  List<SilenceView> _silences = [];
  // L'état vient du service (même processus) : relu toutes les 3 s tant que l'écran est ouvert.
  late final Timer _poll = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());

  @override
  void initState() {
    super.initState();
    platform.invokeMethod<bool>('watching').then((v) => mounted ? setState(() => _on = v) : null);
    _poll;
    _refresh();
  }

  @override
  void dispose() {
    _poll.cancel();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    // La tuile des Réglages rapides a pu changer l'état.
    platform.invokeMethod<bool>('watching').then((v) => mounted && v != _on ? setState(() => _on = v) : null);
    platform
        .invokeMethod<bool>('batteryFree')
        .then((v) => mounted && v != null && v != _batteryFree ? setState(() => _batteryFree = v) : null);
    try {
      setState(() => _statuses = watchStatuses());
    } catch (_) {} // core pas encore prêt
    listSilences().then((s) => mounted ? setState(() => _silences = s) : null, onError: (_) {});
  }

  Future<void> _set(bool on) async {
    final now = await platform.invokeMethod<bool>('setWatching', on) ?? false;
    if (!mounted) return;
    setState(() => _on = now);
    if (on && !now) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Autorisez les notifications dans les réglages Android.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            secondary: const Icon(Icons.notifications_active_outlined),
            title: const Text('Notifications'),
            subtitle: const Text('Alertes en direct, sans serveur push. Une notification discrète reste affichée.'),
            value: _on ?? false,
            onChanged: _on == null ? null : _set,
          ),
          if (_on == true && !_batteryFree)
            ListTile(
              contentPadding: const EdgeInsets.only(left: 20, right: 8),
              leading: Icon(Icons.battery_alert_outlined, color: Theme.of(context).colorScheme.error),
              title: const Text('Économie de batterie active'),
              subtitle: const Text('Android peut couper les alertes. Autorisez l\'app à fonctionner en arrière-plan.'),
              trailing: TextButton(
                onPressed: () => platform.invokeMethod('requestBatteryFree'),
                child: const Text('Autoriser'),
              ),
            ),
          if (_on == true)
            for (final st in _statuses)
              ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: Icon(
                  st.state == WatchStateDto.connected ? Icons.check_circle_outline : Icons.error_outline,
                  color: st.state == WatchStateDto.connected
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.error,
                ),
                title: Text(widget.servers.where((s) => s.id == st.serverId).firstOrNull?.name ?? 'Serveur'),
                subtitle: Text(watchLabel(st)),
              ),
          for (final s in _silences)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 20, right: 8),
              leading: const Icon(Icons.notifications_paused_outlined),
              title: Text('${s.camera} en silence'),
              subtitle: Text(
                'Jusqu\'à ${hourMinute(DateTime.fromMillisecondsSinceEpoch((s.until * 1000).round()))}'
                '${widget.servers.length > 1 ? ' · ${widget.servers.where((x) => x.id == s.serverId).firstOrNull?.name ?? ''}' : ''}',
              ),
              trailing: TextButton(
                onPressed: () async {
                  await cancelSilence(serverId: s.serverId, camera: s.camera);
                  _refresh();
                },
                child: const Text('Annuler'),
              ),
            ),
          if (_on == true)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: const Icon(Icons.notification_add_outlined),
              title: const Text('Envoyer une notification d\'essai'),
              onTap: () async {
                final ok = await platform.invokeMethod<bool>('testNotification') ?? false;
                if (!ok && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Notifications bloquées : autorisez-les dans les réglages Android.')),
                  );
                }
              },
            ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: const Icon(Icons.rule),
            title: const Text('Règles de notification'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RulesScreen())),
          ),
        ],
      ),
    );
  }
}

class _ServerCard extends StatefulWidget {
  const _ServerCard({required this.server, required this.onTap});
  final ServerView server;
  final VoidCallback onTap;

  @override
  State<_ServerCard> createState() => _ServerCardState();
}

class _ServerCardState extends State<_ServerCard> {
  late final Future<ServerStatus> _status = checkServer(id: widget.server.id);

  @override
  Widget build(BuildContext context) {
    final s = widget.server;
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        onTap: widget.onTap,
        title: Text(s.name),
        subtitle: FutureBuilder(
          future: _status,
          builder: (context, snap) {
            if (snap.hasError) {
              return Text(describeError(snap.error!), style: TextStyle(color: colors.error));
            }
            final st = snap.data;
            if (st == null) return const Text('Vérification…');
            final route = st.route == RouteDto.local ? 'réseau local' : 'accès distant';
            return Text('Frigate ${st.version} · $route');
          },
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!s.active) const Icon(Icons.warning_amber),
            if (!isTv)
              PopupMenuButton<int>(
                tooltip: 'Plus',
                onSelected: (_) => sendServerToTv(context, s),
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 0,
                    child: ListTile(leading: Icon(Icons.tv), title: Text('Envoyer vers une télé')),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class ServerForm extends StatefulWidget {
  const ServerForm({super.key, this.server});
  final ServerView? server;

  @override
  State<ServerForm> createState() => _ServerFormState();
}

class _ServerFormState extends State<ServerForm> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.server?.name);
  late final _local = TextEditingController(text: widget.server?.localUrl);
  late final _remote = TextEditingController(text: widget.server?.remoteUrl);
  late final _user = TextEditingController(text: widget.server?.username);
  final _password = TextEditingController();
  final _identity = TextEditingController();
  // Les valeurs secrètes ne sont jamais relues : un en-tête enregistré s'affiche par son nom,
  // et sa valeur laissée vide garde celle enregistrée.
  late final _headers = <_HeaderRow>[
    for (final n in widget.server?.headerNames ?? const <String>[]) _HeaderRow(n, saved: true),
  ];
  late AuthKindDto _auth = widget.server?.authKind ?? AuthKindDto.frigate;
  late String? _pin = widget.server?.localTlsPin;
  late bool _hasIdentity = widget.server?.hasClientIdentity ?? false;
  bool _removeIdentity = false;
  // Id attribué au premier enregistrement : un second essai modifie au lieu de dupliquer.
  late PlatformInt64? _id = widget.server?.id;
  bool _busy = false;

  bool get _editing => widget.server != null;

  @override
  void dispose() {
    for (final c in [
      _name,
      _local,
      _remote,
      _user,
      _password,
      _identity,
      for (final h in _headers) ...[h.name, h.value],
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar() // le dernier résultat remplace le précédent
    ..showSnackBar(SnackBar(content: Text(text)));

  /// Confiance au premier usage : on montre l'empreinte, l'utilisateur la compare.
  Future<void> _trustLocal() async {
    setState(() => _busy = true);
    try {
      final pin = await tlsFingerprint(url: _local.text.trim());
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          icon: const Icon(Icons.fingerprint),
          title: const Text('Faire confiance à ce certificat ?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Comparez cette empreinte SHA-256 avec celle du serveur '
                '(navigateur ou « openssl x509 -fingerprint -sha256 »).',
              ),
              const SizedBox(height: 12),
              SelectableText(pin, style: const TextStyle(fontFamily: 'monospace')),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Faire confiance')),
          ],
        ),
      );
      if (ok == true) setState(() => _pin = pin);
    } catch (e) {
      _snack(describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _opt(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      final id = await saveServer(
        input: ServerInput(
          id: _id ?? 0,
          name: _name.text.trim(),
          localUrl: _opt(_local),
          remoteUrl: _opt(_remote),
          authKind: _auth,
          username: _auth == AuthKindDto.none ? null : _opt(_user),
          localTlsPin: _opt(_local) == null ? null : _pin,
          password: _auth == AuthKindDto.none || _password.text.isEmpty ? null : _password.text,
          remoteHeaders: [
            for (final h in _headers)
              if (h.name.text.trim().isNotEmpty)
                HeaderEntry(name: h.name.text.trim(), value: h.saved && h.value.text.isEmpty ? null : h.value.text),
          ],
          clientIdentityPem: _identity.text.trim().isNotEmpty ? _identity.text : (_removeIdentity ? '' : null),
        ),
      );
      if (!mounted) return;
      setState(() {
        _id = id;
        if (_identity.text.trim().isNotEmpty) _hasIdentity = true;
        if (_removeIdentity) _hasIdentity = false;
        _removeIdentity = false;
        _identity.clear();
      });
      final st = await checkServer(id: id);
      if (!mounted) return;
      _snack('Connecté à Frigate ${st.version}');
      Navigator.pop(context, true);
    } catch (e) {
      // Enregistré mais injoignable : on reste sur le formulaire pour corriger.
      _snack(describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Supprimer ${widget.server!.name} ?'),
        content: const Text('Les identifiants et l\'historique des alertes de ce serveur seront effacés.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Supprimer')),
        ],
      ),
    );
    if (ok != true) return;
    await deleteServer(id: widget.server!.id);
    if (mounted) Navigator.pop(context, true);
  }

  String? _https(String? v) {
    final t = v?.trim() ?? '';
    if (t.isEmpty) return null;
    if (!t.startsWith('https://')) return 'Adresse en https:// obligatoire';
    // Port interne de Frigate : HTTP en clair, sans authentification.
    if (Uri.tryParse(t)?.port == 5000) return 'Port 5000 : API interne sans authentification. Utilisez le 8971.';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(height: 16);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_editing ? 'Modifier le serveur' : 'Nouveau serveur'),
        actions: [if (_editing) IconButton(onPressed: _busy ? null : _delete, icon: const Icon(Icons.delete_outline))],
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Nom'),
              validator: (v) => v!.trim().isEmpty ? 'Nom requis' : null,
            ),
            gap,
            Text('Réseau local', style: text.titleSmall),
            const SizedBox(height: 8),
            TextFormField(
              controller: _local,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'URL locale (facultatif)',
                hintText: 'https://192.168.1.10:8971',
                helperText: _pin == null ? 'Certificat vérifié par les autorités publiques' : 'Certificat épinglé',
                suffixIcon: IconButton(
                  tooltip: 'Faire confiance au certificat',
                  onPressed: _busy ? null : _trustLocal,
                  icon: Icon(_pin == null ? Icons.fingerprint : Icons.verified_user),
                ),
              ),
              onChanged: (_) => setState(() => _pin = null),
              validator: _https,
            ),
            gap,
            Text('Accès distant (Pangolin)', style: text.titleSmall),
            const SizedBox(height: 8),
            TextFormField(
              controller: _remote,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'URL distante (facultatif)',
                hintText: 'https://frigate.exemple.fr',
              ),
              validator: (v) {
                final err = _https(v);
                if (err != null) return err;
                if (_opt(_local) == null && v!.trim().isEmpty) return 'Au moins une URL';
                return null;
              },
            ),
            gap,
            Text('Authentification', style: text.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<AuthKindDto>(
              segments: const [
                ButtonSegment(value: AuthKindDto.none, label: Text('Aucune')),
                ButtonSegment(value: AuthKindDto.frigate, label: Text('Frigate')),
                ButtonSegment(value: AuthKindDto.basic, label: Text('Basic')),
              ],
              selected: {_auth},
              onSelectionChanged: (s) => setState(() => _auth = s.first),
            ),
            if (_auth != AuthKindDto.none) ...[
              gap,
              TextFormField(
                controller: _user,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Identifiant'),
                validator: (v) => v!.trim().isEmpty ? 'Identifiant requis' : null,
              ),
            ],
            gap,
            if (_auth != AuthKindDto.none) ...[
              TextFormField(
                controller: _password,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Mot de passe',
                  helperText: widget.server?.hasPassword == true ? 'Laisser vide pour garder l\'actuel' : null,
                ),
                validator: (v) => v!.isEmpty && widget.server?.hasPassword != true ? 'Mot de passe requis' : null,
              ),
              gap,
            ],
            Text('En-têtes envoyés au seul accès distant (jeton Pangolin)', style: text.bodySmall),
            for (final (i, h) in _headers.indexed)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: h.name,
                        autocorrect: false,
                        decoration: const InputDecoration(labelText: 'Nom'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: h.value,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(labelText: 'Valeur', hintText: h.saved ? 'enregistrée' : null),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Retirer cet en-tête',
                      onPressed: () => setState(() => _headers.removeAt(i).dispose()),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                  ],
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _headers.add(_HeaderRow(''))),
                icon: const Icon(Icons.add),
                label: const Text('Ajouter un en-tête'),
              ),
            ),
            if (widget.server?.remoteUrl != null && widget.server!.active)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => SsoScreen(server: widget.server!))),
                  icon: const Icon(Icons.login),
                  label: const Text('Connexion SSO Pangolin'),
                ),
              ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Certificat client (mTLS)'),
              subtitle: Text(
                _removeIdentity
                    ? 'Sera retiré à l\'enregistrement'
                    : (_hasIdentity
                          ? 'Un certificat est enregistré'
                          : 'Facultatif : seulement si votre proxy l\'exige'),
              ),
              children: [
                TextField(
                  controller: _identity,
                  minLines: 3,
                  maxLines: 6,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.multiline,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: InputDecoration(
                    labelText: _hasIdentity
                        ? 'Remplacer (certificat + clé privée, PEM)'
                        : 'Certificat + clé privée (PEM)',
                    hintText: '-----BEGIN CERTIFICATE-----\n…\n-----BEGIN PRIVATE KEY-----\n…',
                  ),
                ),
                if (_hasIdentity)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => setState(() => _removeIdentity = !_removeIdentity),
                      icon: Icon(_removeIdentity ? Icons.undo : Icons.delete_outline),
                      label: Text(_removeIdentity ? 'Garder le certificat' : 'Retirer le certificat'),
                    ),
                  ),
              ],
            ),
            gap,
            FilledButton(
              onPressed: _busy ? null : _save,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              child: _busy
                  ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3))
                  : const Text('Enregistrer et tester'),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderRow {
  _HeaderRow(String name, {this.saved = false}) : name = TextEditingController(text: name);
  final TextEditingController name;
  final TextEditingController value = TextEditingController();

  /// Enregistré : valeur vide = garder l'actuelle.
  final bool saved;

  void dispose() {
    name.dispose();
    value.dispose();
  }
}
