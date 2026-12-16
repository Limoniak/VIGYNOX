import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64;

import 'explore.dart';
import 'health.dart';
import 'live.dart';
import 'lock.dart';
import 'review.dart';
import 'servers.dart';
import 'sso.dart';
import 'src/rust/api/core.dart' as core;
import 'src/rust/api/core.dart' show ServerView;
import 'src/rust/frb_generated.dart';

/// Lien frigate://… reçu d'une notification, en attente d'être traité par la coquille.
final pendingLink = ValueNotifier<String?>(null);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  // Clé des secrets : gardée par le Keystore Android, jamais écrite en clair.
  final boot = (await platform.invokeMapMethod<String, Object?>('bootstrap'))!;
  await core.initCore(dbPath: boot['dbPath']! as String, dataKey: boot['dataKey']! as Uint8List);
  pendingLink.value = boot['link'] as String?;
  lockEnabled.value = boot['lock'] == true;
  appVersion = boot['version'] as String? ?? '';
  uiPrefs.addAll((boot['ui'] as Map? ?? {}).cast<String, String>());
  platform.setMethodCallHandler((call) async {
    if (call.method == 'openLink') pendingLink.value = call.arguments as String;
    if (call.method == 'pip') pipMode.value = call.arguments as bool;
  });
  runApp(const FrigateApp());
}

ThemeData _theme(ColorScheme scheme) => ThemeData(
  colorScheme: scheme,
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
  ),
  cardTheme: CardThemeData(
    elevation: 0,
    color: scheme.surfaceContainer,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
  ),
  dialogTheme: DialogThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28))),
);

class FrigateApp extends StatelessWidget {
  const FrigateApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Material You : couleurs du fond d'écran, sinon un bleu par défaut.
    return DynamicColorBuilder(
      builder: (light, dark) {
        const seed = Color(0xFF3B6FB6);
        return MaterialApp(
          title: 'Frigate Mobile',
          // Textes système (calendrier, copier/coller…) en français, sinon dans la langue du téléphone si fournie.
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('fr'), Locale('en')],
          theme: _theme(light ?? ColorScheme.fromSeed(seedColor: seed)),
          darkTheme: _theme(dark ?? ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)),
          home: const Shell(),
          builder: (context, child) => LockGate(child: child!),
        );
      },
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;
  // Serveur affiché, partagé par Live et Review.
  List<ServerView> _servers = [];
  ServerView? _server;

  @override
  void initState() {
    super.initState();
    pendingLink.addListener(_openLink);
    _loadServers().then((_) => _openLink());
  }

  @override
  void dispose() {
    pendingLink.removeListener(_openLink);
    super.dispose();
  }

  /// `frigate://review/<serveur>/<review>[?clip=1]`, `frigate://review`, `frigate://server/<id>`,
  /// `frigate://live/<serveur>/<caméra>`.
  Future<void> _openLink() async {
    final link = pendingLink.value;
    if (link == null || !mounted) return;
    pendingLink.value = null;
    final uri = Uri.tryParse(link);
    if (uri == null || uri.scheme != 'frigate') return;
    final segs = uri.pathSegments;
    if (uri.host == 'server') {
      // « Reconnexion requise » : ouvrir directement la connexion SSO de ce serveur.
      setState(() => _tab = 4);
      final all = await core.listServers();
      final server = all.where((s) => s.id.toString() == segs.firstOrNull && s.remoteUrl != null).firstOrNull;
      if (server != null && mounted) {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => SsoScreen(server: server)));
      }
      return;
    }
    if (uri.host == 'live') {
      // Widget : `frigate://live/<serveur>/<caméra>`.
      await _loadServers();
      final server = _servers.where((s) => s.id.toString() == segs.firstOrNull).firstOrNull;
      setState(() {
        _tab = 0;
        if (server != null) _server = server;
      });
      if (server == null || segs.length < 2) return;
      try {
        final cameras = await core.listCameras(serverId: server.id);
        final camera = cameras.where((c) => c.name == segs[1]).firstOrNull;
        if (camera == null || !mounted) return;
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => LivePlayerScreen(server: server, camera: camera, cameras: cameras),
          ),
        );
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(describeError(e))));
      }
      return;
    }
    if (uri.host != 'review') return;
    await _loadServers();
    final server = _servers.where((s) => s.id.toString() == segs.firstOrNull).firstOrNull;
    setState(() {
      _tab = 1;
      if (server != null) _server = server;
    });
    if (server == null || segs.length < 2 || uri.queryParameters['clip'] != '1') return;
    try {
      final review = await core.getReview(serverId: server.id, reviewId: segs[1]);
      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ClipPlayerScreen(server: server, review: review),
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }

  Future<void> _loadServers() async {
    final all = (await core.listServers()).where((s) => s.active).toList();
    if (!mounted) return;
    setState(() {
      _servers = all;
      _server =
          all.where((s) => s.id == _server?.id).firstOrNull ??
          all.where((s) => s.id.toString() == uiPrefs['server']).firstOrNull ??
          all.firstOrNull;
    });
  }

  Widget _title(String fallback) {
    if (_servers.length < 2) return Text(_server?.name ?? fallback);
    return DropdownButtonHideUnderline(
      child: DropdownButton<PlatformInt64>(
        value: _server?.id,
        borderRadius: BorderRadius.circular(16),
        items: [for (final s in _servers) DropdownMenuItem(value: s.id, child: Text(s.name))],
        onChanged: (id) {
          setState(() => _server = _servers.firstWhere((s) => s.id == id));
          savePref('server', id?.toString());
        },
      ),
    );
  }

  static const _tabs = [
    (Icons.videocam_outlined, Icons.videocam, 'Live'),
    (Icons.history, Icons.history, 'Review'),
    (Icons.travel_explore, Icons.travel_explore, 'Explore'),
    (Icons.monitor_heart_outlined, Icons.monitor_heart, 'Santé'),
    (Icons.dns_outlined, Icons.dns, 'Serveurs'),
  ];

  // Garde l'état des onglets quand la barre passe du bas au côté (rotation, pliable).
  final _stackKey = GlobalKey();

  void _select(int i) {
    setState(() => _tab = i);
    if (i != 4) _loadServers(); // les serveurs ont pu changer dans l'onglet Serveurs
  }

  @override
  Widget build(BuildContext context) {
    final body = IndexedStack(
      key: _stackKey,
      index: _tab,
      children: [
        LiveScreen(visible: _tab == 0, server: _server, title: _title('Live')),
        ReviewScreen(server: _server, title: _title('Review')),
        ExploreScreen(server: _server, title: _title('Explore')),
        HealthScreen(visible: _tab == 3, server: _server, title: _title('Santé')),
        const ServersScreen(),
      ],
    );
    // Tablette, pliable ouvert ou paysage : barre latérale, comme les apps Material 3.
    if (MediaQuery.sizeOf(context).width >= 600) {
      return Scaffold(
        body: Row(
          children: [
            SafeArea(
              right: false,
              child: NavigationRail(
                selectedIndex: _tab,
                onDestinationSelected: _select,
                labelType: NavigationRailLabelType.all,
                groupAlignment: 0,
                destinations: [
                  for (final (icon, selected, label) in _tabs)
                    NavigationRailDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: Text(label)),
                ],
              ),
            ),
            Expanded(child: body),
          ],
        ),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: _select,
        destinations: [
          for (final (icon, selected, label) in _tabs)
            NavigationDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: label),
        ],
      ),
    );
  }
}
