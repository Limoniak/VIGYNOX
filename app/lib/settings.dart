import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'actions.dart' show pickAction;
import 'brand.dart';
import 'false_alarms.dart';
import 'lock.dart';
import 'pair.dart';
import 'push.dart';
import 'review.dart' show hourMinute;
import 'rules.dart';
import 'servers.dart';
import 'src/rust/api/alerts.dart';
import 'src/rust/api/core.dart';
import 'tv.dart';
import 'tv_install.dart';
import 'tv_popup.dart';
import 'ui.dart';

/// Onglet Réglages : serveurs, alertes, affichage, application.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late Future<List<ServerView>> _servers = listServers();
  bool _popups = true; // télé : fenêtres autorisées par Android

  Future<void> _readPopups() async {
    if (!isTv) return;
    final ok = await platform.invokeMethod<bool>('overlayAllowed') ?? true;
    if (mounted) setState(() => _popups = ok);
  }

  @override
  void initState() {
    super.initState();
    _readPopups();
    serversChanged.addListener(_reload);
  }

  @override
  void dispose() {
    serversChanged.removeListener(_reload);
    super.dispose();
  }

  void _reload() => setState(() {
    _servers = listServers();
  });

  Future<void> _edit([ServerView? server]) async {
    await openScreen<bool>(context, ServerForm(server: server));
    if (uiPrefs['pollMinutes'] == 'google') platform.invokeMethod('pushSync');
    serversChanged.value++; // même sans succès : le serveur a pu être enregistré avant l'échec du test
  }

  Future<void> _pair() async {
    await openScreen<bool>(context, const TvPairScreen());
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Réglages')),
      body: FutureBuilder(
        future: _servers,
        builder: (context, snap) {
          if (snap.hasError) return ErrorView(snap.error!, onRetry: _reload);
          final list = snap.data;
          if (list == null) return const Loading();
          return ListView(
            padding: pagePadding,
            children: [
              const SectionTitle('Serveurs'),
              SettingsCard(
                children: [
                  for (final s in list) _ServerTile(key: ValueKey(s.id), server: s, onTap: () => _edit(s)),
                  ListTile(leading: const Icon(Icons.add), title: const Text('Ajouter un serveur'), onTap: _edit),
                  if (isTv)
                    ListTile(
                      leading: const Icon(Icons.phone_android),
                      title: const Text('Configurer depuis le téléphone'),
                      onTap: _pair,
                    ),
                ],
              ),
              if (list.isNotEmpty) ...[
                const SectionTitle('Alertes'),
                _Watch(servers: list),
                SettingsCard(
                  children: [
                    NavTile(
                      icon: Icons.rule,
                      title: 'Règles de notification',
                      subtitle: 'Quoi, quand, comment, et essai d\'une alerte',
                      onTap: () => openScreen(context, const RulesScreen()),
                    ),
                    if (isTv)
                      NavTile(
                        icon: Icons.picture_in_picture_alt_outlined,
                        title: 'Fenêtres d\'alerte',
                        subtitle: _popups
                            ? 'Caméras, taille, position, durée, essai'
                            : 'Aucune ne s\'affiche : autorisation à donner',
                        error: !_popups,
                        onTap: () async {
                          await openScreen(context, const TvPopupScreen());
                          _readPopups();
                        },
                      ),
                    NavTile(
                      icon: Icons.tips_and_updates_outlined,
                      title: 'Réduire les fausses alertes',
                      subtitle: 'Conseils d\'après celles que vous signalez',
                      onTap: () => openScreen(context, FalseAlarmsScreen(servers: list)),
                    ),
                  ],
                ),
              ],
              const SectionTitle('Affichage'),
              const _AppPrefs(),
              const SectionTitle('Application'),
              SettingsCard(
                children: [
                  if (!isTv) const _LockSwitch(),
                  const _Updates(),
                  if (!isTv)
                    NavTile(
                      icon: Icons.connected_tv_outlined,
                      title: 'Installer sur une télé',
                      subtitle: 'Android TV ou Google TV du même réseau',
                      onTap: () => openScreen(context, const TvInstallScreen()),
                    ),
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: const Text('À propos'),
                    onTap: () => showAboutDialog(
                      context: context,
                      applicationName: 'VIGYNOX',
                      applicationIcon: const VigynoxMark(size: 48),
                      applicationVersion: appVersion,
                      applicationLegalese: 'Client libre pour Frigate NVR. Sans lien avec l\'équipe de Frigate.',
                    ),
                  ),
                ],
              ),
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
    return SettingsCard(
      children: [
        ListTile(
          leading: const Icon(Icons.palette_outlined),
          title: const Text('Thème'),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SegmentedButton<ThemeMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: ThemeMode.system, label: FitText('Système')),
                ButtonSegment(value: ThemeMode.light, label: FitText('Clair')),
                ButtonSegment(value: ThemeMode.dark, label: FitText('Sombre')),
              ],
              selected: {themeMode.value},
              onSelectionChanged: (s) => setState(() {
                themeMode.value = s.first;
                savePref('theme', s.first == ThemeMode.system ? null : s.first.name);
              }),
            ),
          ),
        ),
        ChoiceTile(
          icon: Icons.start,
          title: 'Onglet à l\'ouverture',
          value: uiPrefs['startTab'] ?? '0',
          choices: const {'0': 'Live', '1': 'Review', '2': 'Explore'},
          onChanged: (v) => setState(() => savePref('startTab', v == '0' ? null : v)),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.smart_display_outlined),
          title: const Text('Vidéo en direct dans la grille'),
          subtitle: const Text('Sur données mobiles, des images rafraîchies à la place.'),
          value: uiPrefs['gridVideo'] != '0',
          onChanged: (v) => setState(() => savePref('gridVideo', v ? null : '0')),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.volume_up_outlined),
          title: const Text('Son du direct activé'),
          subtitle: const Text('Sinon, le son est coupé à l\'ouverture du direct.'),
          value: uiPrefs['liveSound'] == '1',
          onChanged: (v) => setState(() => savePref('liveSound', v ? '1' : null)),
        ),
      ],
    );
  }
}

/// Surveillance en arrière-plan : service Android qui reçoit les alertes en direct.
class _Watch extends StatefulWidget {
  const _Watch({required this.servers});
  final List<ServerView> servers;

  @override
  State<_Watch> createState() => _WatchState();
}

class _WatchState extends State<_Watch> {
  bool? _on;
  bool _allowed = true; // notifications de l'app autorisées par Android
  bool _refused = false; // activation demandée ici, mais refusée par Android
  bool _batteryFree = true; // exclu de l'optimisation de batterie d'Android
  List<WatchStatusView> _statuses = [];
  List<SilenceView> _silences = [];
  int _mode = 0;
  (String, String)? _night; // heures où « Maison » devient « Nuit »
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
    if (!mounted || !appVisible) return;
    // La tuile des Réglages rapides a pu changer l'état.
    platform.invokeMethod<bool>('watching').then((v) => mounted && v != _on ? setState(() => _on = v) : null);
    platform
        .invokeMethod<bool>('batteryFree')
        .then((v) => mounted && v != null && v != _batteryFree ? setState(() => _batteryFree = v) : null);
    platform.invokeMethod<bool>('notificationsAllowed').then((v) {
      if (!mounted || v == null || v == _allowed) return;
      setState(() => _allowed = v);
      if (v && _refused) _set(true); // autorisées depuis les réglages Android : finir l'activation
    });
    try {
      setState(() => _statuses = watchStatuses());
    } catch (_) {} // core pas encore prêt
    alertMode().then((m) => mounted && m != _mode ? setState(() => _mode = m) : null, onError: (_) {});
    nightHours().then((n) => mounted && n != _night ? setState(() => _night = n) : null, onError: (_) {});
    listSilences().then((s) => mounted ? setState(() => _silences = s) : null, onError: (_) {});
  }

  Future<void> _setMode(int mode) async {
    setState(() => _mode = mode);
    try {
      await setAlertMode(mode: mode);
      final now = await alertMode();
      if (!mounted) return;
      setState(() => _mode = now);
      if (now != mode) say(context, 'Nuit automatique jusqu\'à ${_night?.$2}. Coupez-la pour rester en Maison.');
    } catch (e) {
      if (mounted) say(context, describeError(e));
    }
  }

  Future<void> _setNight((String, String)? hours) async {
    try {
      await setNightHours(hours: hours);
      if (mounted) setState(() => _night = hours);
      _refresh();
    } catch (e) {
      if (mounted) say(context, describeError(e));
    }
  }

  Future<void> _pickPace() async {
    final google = await platform.invokeMethod<bool>('pushAvailable') ?? false;
    if (!mounted) return;
    final before = uiPrefs['pollMinutes'];
    final v = await pickAction(context, 'Alertes en veille', [
      ('0', Icons.bolt_outlined, 'Immédiates'),
      if (google) ('google', Icons.notifications_paused_outlined, 'Immédiates par Google : économe'),
      ('1', Icons.battery_5_bar, 'Chaque minute'),
      ('5', Icons.battery_saver_outlined, 'Toutes les 5 min'),
    ]);
    if (v == null || !mounted) return;
    setState(() => savePref('pollMinutes', v == '0' ? null : v));
    if (v == 'google') {
      await openScreen(context, PushScreen(servers: widget.servers)); // l'inscription part de là
    } else if (before == 'google') {
      await platform.invokeMethod('pushForget');
    }
  }

  Future<void> _set(bool on) async {
    final now = await platform.invokeMethod<bool>('setWatching', on) ?? false;
    if (!mounted) return;
    setState(() {
      _on = now;
      _refused = on && !now;
      if (_refused) _allowed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.notifications_active_outlined),
          title: const Text('Notifications'),
          subtitle: const Text('Alertes en direct. Une notification discrète reste affichée.'),
          value: _on ?? false,
          onChanged: _on == null ? null : _set,
        ),
        if (!_allowed && (_on == true || _refused))
          ListTile(
            leading: Icon(Icons.notifications_off_outlined, color: Theme.of(context).colorScheme.error),
            title: const Text('Bloquées par Android'),
            subtitle: const Text('Aucune alerte ne peut s\'afficher tant que VIGYNOX n\'est pas autorisée.'),
            trailing: TextButton(
              onPressed: () => platform.invokeMethod('openNotificationSettings'),
              child: const Text('Autoriser'),
            ),
          ),
        if (_on == true && !_batteryFree)
          ListTile(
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
            leading: const Icon(Icons.notifications_paused_outlined),
            title: Text('${camLabel(s.camera)} en silence'),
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
        if (_on == true) ...[
          if (!isTv)
            NavTile(
              icon: Icons.battery_saver_outlined,
              title: 'Alertes en veille',
              subtitle: switch (uiPrefs['pollMinutes']) {
                null => 'Immédiates, écran éteint aussi. Consomme le plus de batterie.',
                'google' => 'Écran éteint et non branché : réveil par Google, ou lecture chaque minute s\'il ne répond pas. Sinon, immédiates.',
                final m =>
                  'Écran éteint et non branché : lues ${m == '1' ? 'chaque minute' : 'toutes les $m min'}. Sinon, immédiates.',
              },
              onTap: _pickPace,
            ),
          if (!isTv && uiPrefs['pollMinutes'] == 'google')
            NavTile(
              icon: Icons.notifications_paused_outlined,
              title: 'Alertes par Google',
              subtitle: 'Inscription, état et essai',
              onTap: () => openScreen(context, PushScreen(servers: widget.servers)),
            ),
          ListTile(
            leading: const Icon(Icons.shield_outlined),
            title: const Text('Mode'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Seules les règles prévues pour ce mode vous alertent. Au départ, toutes le sont.'),
                const SizedBox(height: 8),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [for (final (i, m) in alertModes.indexed) ButtonSegment(value: i, label: FitText(m.$1))],
                  selected: {_mode},
                  onSelectionChanged: (s) => _setMode(s.first),
                ),
              ],
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.bedtime_outlined),
            title: const Text('Nuit automatique'),
            subtitle: const Text('Maison devient Nuit à ces heures. Absent ne change pas.'),
            value: _night != null,
            onChanged: (on) => _setNight(on ? ('22:00', '07:00') : null),
          ),
          if (_night case (final from, final to))
            HourRange(
              from: parseHour(from)!,
              to: parseHour(to)!,
              onChanged: (from, to) => _setNight((formatHour(from), formatHour(to))),
            ),
        ],
      ],
    );
  }
}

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
      'adb shell appops set io.github.limoniak.vigynox $op allow',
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
    say(context, message);
  }

  @override
  Widget build(BuildContext context) => ListTile(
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
      say(context, 'Définissez d\'abord un code ou une empreinte dans les réglages Android.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: lockEnabled,
      builder: (context, on, _) => SwitchListTile(
        secondary: const Icon(Icons.fingerprint),
        title: const Text('Verrouiller l\'application'),
        subtitle: const Text(
          'Empreinte, visage ou code après une minute en arrière-plan. Aperçu masqué dans les apps récentes.',
        ),
        value: on,
        onChanged: (v) => _set(context, v),
      ),
    );
  }
}

class _ServerTile extends StatefulWidget {
  const _ServerTile({super.key, required this.server, required this.onTap});
  final ServerView server;
  final VoidCallback onTap;

  @override
  State<_ServerTile> createState() => _ServerTileState();
}

class _ServerTileState extends State<_ServerTile> {
  late Future<ServerStatus> _status = _check();
  bool _certificate = false; // certificat local à accepter : seule raison de ne pas passer par le réseau local

  Future<ServerStatus> _check() async {
    final s = widget.server;
    _certificate = false;
    var local = false;
    try {
      final st = await checkServer(id: s.id);
      local = st.route == RouteDto.local;
      return st;
    } finally {
      if (s.localUrl case final url? when !local) {
        final seen = await untrustedFingerprint(url: url, pin: s.localTlsPin).then((v) => v, onError: (_) => null);
        _certificate = seen != null;
      }
    }
  }

  @override
  void didUpdateWidget(_ServerTile old) {
    super.didUpdateWidget(old);
    // Liste relue (serveur modifié, connexion Pangolin faite) : l'ancien résultat ne vaut plus.
    if (!identical(old.server, widget.server)) _status = _check();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.server;
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      leading: const Icon(Icons.dns_outlined),
      onTap: widget.onTap,
      title: Text(s.name),
      subtitle: FutureBuilder(
        future: _status,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Text('Vérification…');
          final st = snap.data;
          final route = st?.route == RouteDto.local ? 'réseau local' : 'accès distant';
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              st == null
                  ? Text(describeError(snap.error!), style: TextStyle(color: colors.error))
                  : Text('Frigate ${st.version} · $route'),
              if (_certificate)
                const Text('Chez vous ? Touchez, puis « Enregistrer et tester », pour accepter le certificat local.'),
              if (needsSignIn(snap.error))
                TextButton.icon(
                  onPressed: () => signIn(context, s),
                  icon: const Icon(Icons.login),
                  label: const Text('Se connecter'),
                ),
            ],
          );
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
    );
  }
}
