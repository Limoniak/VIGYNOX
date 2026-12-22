import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'actions.dart' show confirmAction;
import 'servers.dart' show platform;
import 'src/rust/api/core.dart' show CoreError, CoreErrorKind;
import 'src/rust/api/tv.dart';
import 'ui.dart';

/// Télé trouvée sur le réseau, d'après ses annonces (voir TvFinder.kt).
class FoundTv {
  FoundTv(this.host, this.name);
  final String host;
  final String name;

  /// Débogage « réseau » (5555) ou « sans fil » (port tiré au hasard) ; null : pas activé, ou pas annoncé.
  int? port;
  bool wireless = false;

  /// Présent tant que la télé affiche un code d'association.
  int? pairingPort;
}

/// Regroupe les annonces par appareil. Un téléphone en débogage s'annonce aussi : seul le nom le distingue.
List<FoundTv> groupTvs(List<Map<Object?, Object?>> services) {
  final byHost = <String, FoundTv>{};
  // La télécommande Android TV d'abord : c'est elle qui donne le vrai nom.
  final sorted = [...services]
    ..sort((a, b) => ('${b['type']}'.contains('tvremote') ? 1 : 0) - ('${a['type']}'.contains('tvremote') ? 1 : 0));
  for (final s in sorted) {
    final host = s['host']! as String;
    final tv = byHost[host] ??= FoundTv(host, s['name']! as String);
    final port = s['port']! as int;
    switch (s['type']! as String) {
      case '_adb-tls-pairing._tcp':
        tv.pairingPort = port;
      case '_adb-tls-connect._tcp':
        tv
          ..port = port
          ..wireless = true;
      case '_adb._tcp':
        tv.port ??= port;
    }
  }
  return byHost.values.toList();
}

/// Téléphone : installe VIGYNOX sur une Android TV du réseau local, sans ordinateur ni clé USB.
class TvInstallScreen extends StatefulWidget {
  const TvInstallScreen({super.key});

  @override
  State<TvInstallScreen> createState() => _TvInstallScreenState();
}

class _TvInstallScreenState extends State<TvInstallScreen> {
  List<FoundTv>? _tvs; // null : recherche en cours
  String? _step; // étape en cours
  String? _done; // télé installée

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    setState(() => _tvs = null);
    List<FoundTv> found = [];
    try {
      found = groupTvs((await platform.invokeListMethod<Map<Object?, Object?>>('findTvs')) ?? []);
    } on PlatformException catch (_) {} // recherche indisponible : reste la saisie de l'adresse
    if (mounted) setState(() => _tvs = found);
  }

  Future<void> _manual() async {
    final address = await showDialog<String>(context: context, builder: (_) => const _AddressDialog());
    if (address == null) return;
    final [host, ...rest] = address.split(':');
    await _install(FoundTv(host, host)..port = int.tryParse(rest.firstOrNull ?? '') ?? 5555);
  }

  bool _refused(Object e) => e is CoreError && e.kind == CoreErrorKind.badCredentials;

  Future<void> _install(FoundTv tv) async {
    setState(() {
      _step = 'Connexion à ${tv.name}… Si elle demande une autorisation, cochez « Toujours autoriser » et acceptez.';
      _done = null;
    });
    try {
      final view = await _connect(tv);
      if (view == null || !mounted) return;
      final (info, port) = view;
      if (!await confirmAction(
        context,
        'Installer sur « ${info.model} » ?',
        info.installed == null
            ? 'VIGYNOX sera installé, puis autorisé à afficher ses fenêtres d\'alerte et à se mettre à jour.'
            : 'La version ${info.installed} est déjà installée : elle sera remplacée par la dernière.',
        action: 'Installer',
      )) {
        return;
      }
      if (!mounted) return;
      setState(() => _step = 'Téléchargement de la version pour télé…');
      final apk = await platform.invokeMethod<String>('tvApk', info.abis);
      if (!mounted) return;
      setState(() => _step = 'Installation sur ${info.model} : une à deux minutes…');
      await tvInstall(host: tv.host, port: port, apkPath: apk!);
      if (mounted) setState(() => _done = info.model);
    } on PlatformException catch (e) {
      if (mounted) say(context, 'Téléchargement impossible : ${e.message}');
    } catch (e) {
      if (mounted) say(context, describeError(e));
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  /// Se connecte, en guidant l'autorisation ; null si l'utilisateur renonce ou si la télé n'est pas prête.
  Future<(TvView, int)?> _connect(FoundTv tv) async {
    final port = tv.port ?? 5555;
    try {
      return (await tvConnect(host: tv.host, port: port), port);
    } on CoreError catch (e) {
      if (e.kind == CoreErrorKind.offline) {
        if (mounted) await _showHelp(tv);
        return null;
      }
      if (!_refused(e)) rethrow;
    }
    if (!mounted) return null;
    if (tv.wireless) {
      final paired = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _PairDialog(tv: tv),
      );
      if (paired != true) return null;
      return (await tvConnect(host: tv.host, port: port), port);
    }
    // Pas d'essais en boucle : chacun rouvrirait la fenêtre de la télé et décocherait « Toujours autoriser ».
    while (mounted &&
        await confirmAction(
          context,
          'Accord à donner sur la télé',
          'La télé demande « Autoriser le débogage ? ». Avec sa télécommande, cochez « Toujours autoriser », '
              'puis acceptez. Si la fenêtre n\'est plus là, touchez « J\'ai accepté » : elle reviendra.',
          action: 'J\'ai accepté',
        )) {
      try {
        return (await tvConnect(host: tv.host, port: port), port);
      } on CoreError catch (e) {
        if (!_refused(e)) rethrow;
      }
    }
    return null;
  }

  Future<void> _showHelp(FoundTv tv) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Débogage à activer sur la télé'),
      content: SingleChildScrollView(child: Text('« ${tv.name} » (${tv.host}) refuse la connexion.\n\n$_debugSteps')),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
    ),
  );

  static const _debugSteps =
      '1. Sur la télé : Paramètres › Système › À propos, puis appuyez 7 fois sur « Build du système ».\n'
      '2. Revenez à Paramètres › Système › Options pour les développeurs.\n'
      '3. Activez « Débogage USB » (ou « Débogage réseau »). S\'il n\'agit que par câble, '
      'activez « Débogage sans fil ».';

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final tvs = _tvs;
    return PopScope(
      canPop: _step == null, // quitter couperait l'installation sans le dire
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) say(context, 'Installation en cours : patientez.');
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Installer sur une télé'),
          actions: [
            IconButton(
              tooltip: 'Chercher à nouveau',
              onPressed: tvs == null || _step != null ? null : _search,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: pagePadding,
            children: [
              if (_done != null)
                Notice(
                  'VIGYNOX est installé et ouvert sur « $_done ». Sur la télé, choisissez « Configurer depuis mon '
                  'téléphone », puis ici Réglages › ⋮ du serveur › « Envoyer vers une télé ».\n\n'
                  'Vous pouvez maintenant couper le débogage sur la télé : elle n\'en a plus besoin.',
                  icon: Icons.check_circle_outline,
                ),
              if (_step != null)
                SettingsCard(
                  children: [
                    ListTile(
                      leading: const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)),
                      title: Text(_step!),
                    ),
                  ],
                ),
              const SectionTitle('Télés du réseau'),
              SettingsCard(
                children: [
                  if (tvs == null)
                    const ListTile(
                      leading: SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)),
                      title: Text('Recherche…'),
                    )
                  else ...[
                    if (tvs.isEmpty)
                      const ListTile(title: Text('Aucune télé trouvée. Est-elle allumée et sur le même Wi-Fi ?')),
                    for (final tv in tvs)
                      ListTile(
                        leading: const Icon(Icons.tv),
                        title: Text(tv.name),
                        subtitle: Text(tv.port == null ? tv.host : '${tv.host} · débogage activé'),
                        enabled: _step == null,
                        onTap: () => _install(tv),
                      ),
                  ],
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('Saisir l\'adresse de la télé'),
                    enabled: _step == null,
                    onTap: _manual,
                  ),
                ],
              ),
              const SectionTitle('Avant de commencer'),
              SettingsCard(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Text(
                      '$_debugSteps\n\nPuis touchez la télé dans la liste ci-dessus. Les noms des menus varient '
                      'selon les marques.',
                      style: text.bodyMedium,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog();

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _ok() => Navigator.pop(context, _field.text.trim().isEmpty ? null : _field.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Adresse de la télé'),
    content: TextField(
      controller: _field,
      autofocus: true,
      keyboardType: TextInputType.url,
      decoration: const InputDecoration(
        hintText: '192.168.1.20',
        helperText: 'Dans Paramètres › Réseau de la télé. Ajoutez « :port » s\'il n\'est pas 5555.',
        helperMaxLines: 3,
      ),
      onSubmitted: (_) => _ok(),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
      FilledButton(onPressed: _ok, child: const Text('Continuer')),
    ],
  );
}

/// Débogage sans fil : code à 6 chiffres affiché par la télé, à saisir une seule fois.
class _PairDialog extends StatefulWidget {
  const _PairDialog({required this.tv});
  final FoundTv tv;

  @override
  State<_PairDialog> createState() => _PairDialogState();
}

class _PairDialogState extends State<_PairDialog> {
  final _code = TextEditingController();
  late final _port = TextEditingController(text: widget.tv.pairingPort?.toString());
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      setState(() => _error = 'Saisissez le port affiché par la télé.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await tvPair(host: widget.tv.host, port: port, code: _code.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = describeError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Associer la télé'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Sur la télé : Options pour les développeurs › Débogage sans fil › « Associer l\'appareil avec un code ». '
            'Laissez le code affiché, et recopiez-le ici.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _code,
            autofocus: true,
            keyboardType: TextInputType.number,
            maxLength: 7,
            decoration: const InputDecoration(labelText: 'Code à 6 chiffres', counterText: ''),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _port,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Port d\'association',
              helperText: 'Le nombre après « : » sous le code',
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Annuler')),
      FilledButton(onPressed: _busy ? null : _pair, child: const Text('Associer')),
    ],
  );
}
