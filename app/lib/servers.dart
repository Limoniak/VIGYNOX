import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64;
import 'package:material_ui/material_ui.dart';

import 'pair.dart';
import 'tv.dart';
import 'brand.dart';
import 'sso.dart';
import 'src/rust/api/core.dart';
import 'ui.dart';

export 'ui.dart' show describeError, EmptyList;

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

/// Les serveurs ont changé (ajout, modification) : le shell relit la liste.
final serversChanged = ValueNotifier<int>(0);

/// Aucun serveur encore : accueil du premier lancement, avec l'ajout à portée de main.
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

  /// Bouton empreinte : demande le certificat au serveur et le fait accepter.
  Future<void> _trustLocal() async {
    setState(() => _busy = true);
    try {
      await _confirmPin(await tlsFingerprint(url: _local.text.trim()));
    } catch (e) {
      if (mounted) _snack(describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Confiance au premier usage : on montre l'empreinte, l'utilisateur la compare.
  Future<void> _confirmPin(String pin) async {
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.fingerprint),
        title: Text(_pin == null || _pin == pin ? 'Faire confiance à ce certificat ?' : 'Le certificat a changé'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Frigate crée lui-même son certificat : l\'app ne peut pas le vérifier seule. '
                'N\'acceptez que si vous êtes sur votre propre réseau.\n\n'
                'Pour être sûr, comparez cette empreinte SHA-256 avec celle affichée par votre navigateur.',
              ),
              const SizedBox(height: 12),
              SelectableText(pin, style: const TextStyle(fontFamily: 'monospace')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Faire confiance')),
        ],
      ),
    );
    if (ok == true && mounted) setState(() => _pin = pin);
  }

  /// Teste le serveur enregistré. Pangolin demande une connexion : sa page s'ouvre, puis nouvel essai.
  Future<ServerStatus> _check(PlatformInt64 id) async {
    try {
      return await checkServer(id: id);
    } on CoreError catch (e) {
      if (e.kind != CoreErrorKind.authRequired || !mounted) rethrow;
      final server = (await listServers()).firstWhere((s) => s.id == id);
      if (!mounted || await openScreen<bool>(context, SsoScreen(server: server)) != true) rethrow;
      return checkServer(id: id);
    }
  }

  String? _opt(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      // Certificat local inconnu : le demander ici, sinon l'app passerait par l'accès distant sans rien dire.
      if (_opt(_local) case final url?) {
        final seen = await untrustedFingerprint(url: url, pin: _pin);
        if (seen != null) await _confirmPin(seen);
        if (!mounted) return;
      }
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
      final st = await _check(id);
      if (!mounted) return;
      _snack('Connecté à Frigate ${st.version}');
      Navigator.pop(context, true);
    } catch (e) {
      // Enregistré mais injoignable : on reste sur le formulaire pour corriger.
      if (!mounted) return;
      final account = _auth == AuthKindDto.none && e is CoreError && e.kind == CoreErrorKind.badCredentials;
      _snack(account ? 'Frigate demande un compte : choisissez « Frigate » sous Authentification.' : describeError(e));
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
      body: SafeArea(
        top: false,
        child: Form(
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
                  helperText: _pin == null ? 'Certificat vérifié à l\'enregistrement' : 'Certificat épinglé',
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
                  ButtonSegment(value: AuthKindDto.none, label: FitText('Aucune')),
                  ButtonSegment(value: AuthKindDto.frigate, label: FitText('Frigate')),
                  ButtonSegment(value: AuthKindDto.basic, label: FitText('Basic')),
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
                        Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => SsoScreen(server: widget.server!))),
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
