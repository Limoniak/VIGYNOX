import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'review.dart' show hourMinute;
import 'rules.dart';
import 'src/rust/api/core.dart';

const platform = MethodChannel('frigate/platform');

String describeError(Object e) {
  if (e is! CoreError) return 'Erreur inattendue : $e';
  return switch (e.kind) {
    CoreErrorKind.authRequired => 'Connexion SSO requise (Pangolin).',
    CoreErrorKind.badCredentials => 'Identifiant ou mot de passe refusé.',
    CoreErrorKind.offline => 'Serveur injoignable.',
    CoreErrorKind.invalid => e.message,
    CoreErrorKind.other => e.message,
  };
}

class ServersScreen extends StatefulWidget {
  const ServersScreen({super.key});

  @override
  State<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends State<ServersScreen> {
  late Future<List<ServerView>> _servers = listServers();

  void _reload() => setState(() => _servers = listServers());

  Future<void> _edit([ServerView? server]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ServerForm(server: server)),
    );
    if (saved == true) _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Serveurs')),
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
            children: [_WatchSwitch(servers: list), for (final s in list) _ServerCard(server: s, onTap: () => _edit(s))],
          );
        },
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

class _WatchSwitch extends StatefulWidget {
  const _WatchSwitch({required this.servers});
  final List<ServerView> servers;

  @override
  State<_WatchSwitch> createState() => _WatchSwitchState();
}

class _WatchSwitchState extends State<_WatchSwitch> {
  bool? _on;
  List<WatchStatusView> _statuses = [];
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
    try {
      setState(() => _statuses = watchStatuses());
    } catch (_) {} // core pas encore prêt
  }

  Future<void> _set(bool on) async {
    final now = await platform.invokeMethod<bool>('setWatching', on) ?? false;
    if (!mounted) return;
    setState(() => _on = now);
    if (on && !now) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Autorisez les notifications dans les réglages Android.')),
      );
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
        trailing: s.active ? null : const Icon(Icons.warning_amber),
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
  final _headers = <(TextEditingController, TextEditingController)>[];
  late AuthKindDto _auth = widget.server?.authKind ?? AuthKindDto.frigate;
  late String? _pin = widget.server?.localTlsPin;
  // Les secrets ne sont jamais relus : en édition, on les garde sauf demande explicite.
  late bool _replaceSecrets = widget.server == null;
  bool _busy = false;

  bool get _editing => widget.server != null;

  @override
  void dispose() {
    for (final c in [_name, _local, _remote, _user, _password, for (final (n, v) in _headers) ...[n, v]]) {
      c.dispose();
    }
    super.dispose();
  }

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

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
              const Text('Comparez cette empreinte SHA-256 avec celle du serveur '
                  '(navigateur ou « openssl x509 -fingerprint -sha256 »).'),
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
          id: widget.server?.id ?? 0,
          name: _name.text.trim(),
          localUrl: _opt(_local),
          remoteUrl: _opt(_remote),
          authKind: _auth,
          username: _auth == AuthKindDto.none ? null : _opt(_user),
          localTlsPin: _opt(_local) == null ? null : _pin,
          secrets: _replaceSecrets
              ? SecretsInput(
                  password: _auth == AuthKindDto.none ? null : _password.text,
                  remoteHeaders: [
                    for (final (n, v) in _headers)
                      if (n.text.trim().isNotEmpty) HeaderEntry(name: n.text.trim(), value: v.text),
                  ],
                  clientIdentityPem: null,
                )
              : null,
        ),
      );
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
        actions: [
          if (_editing) IconButton(onPressed: _busy ? null : _delete, icon: const Icon(Icons.delete_outline)),
        ],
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
              decoration: const InputDecoration(labelText: 'URL distante (facultatif)', hintText: 'https://frigate.exemple.fr'),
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
            if (_editing)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Remplacer le mot de passe et les en-têtes'),
                subtitle: const Text('Sinon, ceux enregistrés sont conservés.'),
                value: _replaceSecrets,
                onChanged: (v) => setState(() => _replaceSecrets = v),
              ),
            if (_replaceSecrets) ...[
              if (_auth != AuthKindDto.none) ...[
                TextFormField(
                  controller: _password,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'Mot de passe'),
                  validator: (v) => v!.isEmpty ? 'Mot de passe requis' : null,
                ),
                gap,
              ],
              Text('En-têtes envoyés au seul accès distant (jeton Pangolin)', style: text.bodySmall),
              for (final (i, (n, v)) in _headers.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      Expanded(child: TextField(controller: n, autocorrect: false, decoration: const InputDecoration(labelText: 'Nom'))),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: v,
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(labelText: 'Valeur'),
                        ),
                      ),
                      IconButton(
                        onPressed: () => setState(() {
                          final (a, b) = _headers.removeAt(i);
                          a.dispose();
                          b.dispose();
                        }),
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
                    ],
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _headers.add((TextEditingController(), TextEditingController()))),
                  icon: const Icon(Icons.add),
                  label: const Text('Ajouter un en-tête'),
                ),
              ),
            ],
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
