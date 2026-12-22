import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show AndroidAudioConfiguration, WebRTC;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64;
import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'brand.dart';
import 'explore.dart';
import 'health.dart';
import 'live.dart';
import 'lock.dart';
import 'review.dart';
import 'servers.dart';
import 'settings.dart';
import 'tv.dart';
import 'src/rust/api/core.dart' as core;
import 'src/rust/api/core.dart' show ServerView;
import 'src/rust/frb_generated.dart';
import 'ui.dart';

/// Lien frigate://… reçu d'une notification, en attente d'être traité par la coquille.
final pendingLink = ValueNotifier<String?>(null);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  // WebRTC : le son du direct est un son média (volume média, haut-parleur), pas un appel téléphonique.
  if (Platform.isAndroid) {
    await WebRTC.initialize(options: {'androidAudioConfiguration': AndroidAudioConfiguration.media.toMap()});
  }
  platform.setMethodCallHandler((call) async {
    if (call.method == 'openLink') pendingLink.value = call.arguments as String;
    if (call.method == 'pip') pipMode.value = call.arguments as bool;
  });
  await _boot();
}

/// Ouvre le core, puis l'app. Keystore ou base indisponible : l'erreur et « Réessayer », jamais un écran noir.
Future<void> _boot() async {
  try {
    await _openCore();
    runApp(const FrigateApp());
  } catch (e) {
    runApp(
      FrigateApp(
        home: Scaffold(body: ErrorView(e, onRetry: _boot)),
      ),
    );
  }
}

Future<void> _openCore() async {
  // Clé des secrets : gardée par le Keystore Android, jamais écrite en clair.
  final boot = (await platform.invokeMapMethod<String, Object?>('bootstrap'))!;
  await core.initCore(dbPath: boot['dbPath']! as String, dataKey: boot['dataKey']! as Uint8List);
  pendingLink.value = boot['link'] as String?;
  lockEnabled.value = boot['lock'] == true;
  appVersion = boot['version'] as String? ?? '';
  isTv = boot['tv'] == true;
  uiPrefs.addAll((boot['ui'] as Map? ?? {}).cast<String, String>());
  themeMode.value = themeFromPref(uiPrefs['theme']);
}

/// Formes et tailles communes : cartes de 24, champs et images de 16, boutons d'au moins 48 de haut.
ThemeData _theme(ColorScheme scheme) {
  const button = Size(64, 48);
  final text = ThemeData(brightness: scheme.brightness).textTheme;
  // Télécommande : l'élément sélectionné doit se voir du canapé, la teinte de Material est trop légère.
  final ring = !isTv
      ? null
      : WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused) ? BorderSide(color: scheme.onSurface, width: 3) : null,
        );
  return ThemeData(
    colorScheme: scheme,
    focusColor: isTv ? scheme.primary.withValues(alpha: 0.3) : null,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      // « Underline » : l'étiquette reste dans le champ au lieu de chevaucher son bord.
      border: UnderlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
      focusedBorder: UnderlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.primary, width: isTv ? 4 : 2),
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    dialogTheme: DialogThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28))),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      scrolledUnderElevation: 0,
      titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w600),
    ),
    listTileTheme: const ListTileThemeData(contentPadding: EdgeInsets.symmetric(horizontal: 16)),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: button).copyWith(side: ring),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(minimumSize: button).copyWith(side: ring),
    ),
    textButtonTheme: TextButtonThemeData(style: ButtonStyle(side: ring)),
    iconButtonTheme: IconButtonThemeData(style: ButtonStyle(side: ring)),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        overlayColor: !isTv
            ? null
            : WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.focused) ? scheme.onSurface.withValues(alpha: 0.3) : null,
              ),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
    ),
    chipTheme: ChipThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    popupMenuTheme: PopupMenuThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
  );
}

class FrigateApp extends StatelessWidget {
  const FrigateApp({super.key, this.home = const Shell()});
  final Widget home;

  @override
  Widget build(BuildContext context) {
    // Palette de la charte VIGYNOX : accent Electric Blue, textes Deep Navy, fonds Soft White ou Deep Navy.
    ColorScheme scheme(Brightness b) {
      final light = b == Brightness.light;
      final base = ColorScheme.fromSeed(
        seedColor: electricBlue,
        brightness: b,
        dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
      );
      final surface = light ? softWhite : deepNavy;
      // Cartes, menus et champs : le fond de la charte teinté de bleu, pas les gris neutres de Material.
      Color tint(double t) => Color.lerp(surface, base.primary, t)!;
      return base.copyWith(
        surface: surface,
        onSurface: light ? deepNavy : softWhite,
        surfaceContainerLowest: tint(0.02),
        surfaceContainerLow: tint(0.04),
        surfaceContainer: tint(0.06),
        surfaceContainerHigh: tint(0.09),
        surfaceContainerHighest: tint(0.13),
      );
    }

    return ValueListenableBuilder(
      valueListenable: themeMode,
      builder: (context, mode, _) => MaterialApp(
        themeMode: mode,
        title: 'VIGYNOX',
        // Textes système (calendrier, copier/coller…) en français, sinon dans la langue du téléphone si fournie.
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('fr'), Locale('en')],
        theme: _theme(scheme(Brightness.light)),
        darkTheme: _theme(scheme(Brightness.dark)),
        home: home,
        builder: (context, child) => LockGate(child: isTv ? TvKeys(child: child!) : child!),
      ),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = int.tryParse(uiPrefs['startTab'] ?? '') ?? 0; // onglet choisi dans les préférences
  // Serveur affiché, partagé par Live et Review.
  List<ServerView> _servers = [];
  ServerView? _server;
  int _edits = 0; // serveur modifié ou session renouvelée : les onglets repartent de zéro
  int _unseen = 0; // alertes des dernières 24 h pas encore vues : badge de l'onglet Review
  late final Timer _badgeTimer = Timer.periodic(const Duration(minutes: 1), (_) {
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _loadBadge();
  });

  @override
  void initState() {
    super.initState();
    pendingLink.addListener(_openLink);
    reviewsChanged.addListener(_loadBadge);
    serversChanged.addListener(_serversEdited);
    _loadServers().then((_) => _openLink());
    _badgeTimer;
  }

  @override
  void dispose() {
    pendingLink.removeListener(_openLink);
    reviewsChanged.removeListener(_loadBadge);
    serversChanged.removeListener(_serversEdited);
    _badgeTimer.cancel();
    super.dispose();
  }

  void _loadBadge() {
    final s = _server;
    if (s == null) return;
    core.unreviewedAlerts(serverId: s.id).then(
      (n) {
        if (mounted && _server?.id == s.id && n != _unseen) setState(() => _unseen = n);
      },
      onError: (_) {}, // hors ligne : on garde le dernier compte
    );
  }

  /// `frigate://review/<serveur>/<review>[?clip=1]`, `frigate://review`, `frigate://server/<id>`,
  /// `frigate://live/<serveur>/<caméra>`, `frigate://health`.
  Future<void> _openLink() async {
    final link = pendingLink.value;
    if (link == null || !mounted) return;
    pendingLink.value = null;
    final uri = Uri.tryParse(link);
    if (uri == null || uri.scheme != 'frigate') return;
    final segs = uri.pathSegments;
    if (uri.host == 'server') {
      // « Reconnexion requise » : la page Pangolin, ou le formulaire si c'est le mot de passe qui est refusé.
      setState(() => _tab = 4);
      final server = (await core.listServers()).where((s) => s.id.toString() == segs.firstOrNull).firstOrNull;
      if (server == null) return;
      try {
        await core.checkServer(id: server.id);
      } catch (e) {
        if (!mounted) return;
        if (needsSignIn(e)) return signIn(context, server);
        if (e is! core.CoreError || e.kind != core.CoreErrorKind.badCredentials) return; // la ligne du serveur le dit
        await openScreen<bool>(context, ServerForm(server: server));
        serversChanged.value++;
      }
      return;
    }
    if (uri.host == 'health') return setState(() => _tab = 3); // « serveur injoignable »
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
        if (mounted) say(context, describeError(e));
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
      if (mounted) say(context, describeError(e));
    }
  }

  void _serversEdited() {
    _edits++;
    _loadServers();
  }

  /// Une seule fois, dès qu'un serveur existe : sans cela, les alertes restent coupées sans que rien ne le dise.
  Future<void> _proposeAlerts() async {
    if (_servers.isEmpty || uiPrefs['alertsAsked'] != null) return;
    savePref('alertsAsked', '1');
    if (await platform.invokeMethod<bool>('watching') != false || !mounted) return;
    if (!await confirmAction(
      context,
      'Recevoir les alertes ?',
      'VIGYNOX vous prévient dès que Frigate signale une personne, une voiture… avec l\'image. '
          'Tout se règle ensuite dans Réglages › Alertes.',
      action: 'Activer',
    )) {
      return;
    }
    if (await platform.invokeMethod<bool>('setWatching', true) != true && mounted) {
      say(context, 'Android bloque les notifications : autorisez-les depuis Réglages › Alertes.');
    }
  }

  Future<void> _loadServers() async {
    // Un serveur aux identifiants illisibles reste affiché : son erreur dit quoi faire.
    final all = await core.listServers();
    if (!mounted) return;
    setState(() {
      _servers = all;
      _server =
          all.where((s) => s.id == _server?.id).firstOrNull ??
          all.where((s) => s.id.toString() == uiPrefs['server']).firstOrNull ??
          all.firstOrNull;
    });
    _loadBadge();
    _proposeAlerts();
  }

  Widget _title(String fallback) {
    if (_servers.length < 2) return Text(_server?.name ?? fallback);
    return DropdownButtonHideUnderline(
      child: DropdownButton<PlatformInt64>(
        value: _server?.id,
        borderRadius: BorderRadius.circular(16),
        items: [for (final s in _servers) DropdownMenuItem(value: s.id, child: Text(s.name))],
        onChanged: (id) {
          setState(() {
            _server = _servers.firstWhere((s) => s.id == id);
            _unseen = 0;
          });
          savePref('server', id?.toString());
          _loadBadge();
        },
      ),
    );
  }

  static const _tabs = [
    (Icons.videocam_outlined, Icons.videocam, 'Live'),
    (Icons.history, Icons.history, 'Review'),
    (Icons.travel_explore, Icons.travel_explore, 'Explore'),
    (Icons.monitor_heart_outlined, Icons.monitor_heart, 'Santé'),
    (Icons.settings_outlined, Icons.settings, 'Réglages'),
  ];

  // Garde l'état des onglets quand la barre passe du bas au côté (rotation, pliable).
  final _stackKey = GlobalKey();

  void _select(int i) {
    setState(() => _tab = i);
    if (i != 4) _loadServers(); // les serveurs ont pu changer dans l'onglet Réglages ; relit aussi le badge
  }

  /// Icône d'onglet, avec le nombre d'alertes non vues sur Review.
  Widget _icon(int i, IconData icon) =>
      i == 1 && _unseen > 0 ? Badge(label: Text(_unseen > 99 ? '99+' : '$_unseen'), child: Icon(icon)) : Icon(icon);

  @override
  Widget build(BuildContext context) {
    final body = IndexedStack(
      key: _stackKey,
      index: _tab,
      children: [
        LiveScreen(key: ValueKey((0, _edits)), visible: _tab == 0, server: _server, title: _title('Live')),
        ReviewScreen(key: ValueKey((1, _edits)), server: _server, title: _title('Review')),
        ExploreScreen(key: ValueKey((2, _edits)), server: _server, title: _title('Explore')),
        HealthScreen(key: ValueKey((3, _edits)), visible: _tab == 3, server: _server, title: _title('Santé')),
        const SettingsScreen(),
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
                scrollable: true, // téléphone à l'horizontale, clavier ouvert
                destinations: [
                  for (final (i, (icon, selected, label)) in _tabs.indexed)
                    NavigationRailDestination(
                      icon: _icon(i, icon),
                      selectedIcon: _icon(i, selected),
                      label: Text(label),
                    ),
                ],
              ),
            ),
            // Le côté gauche appartient déjà à la barre.
            Expanded(
              child: Builder(
                builder: (context) => MediaQuery.removePadding(
                  context: context, // celui du Scaffold, qui a déjà retiré le clavier
                  removeLeft: true,
                  child: SafeArea(top: false, bottom: false, child: body),
                ),
              ),
            ),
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
          for (final (i, (icon, selected, label)) in _tabs.indexed)
            NavigationDestination(icon: _icon(i, icon), selectedIcon: _icon(i, selected), label: label),
        ],
      ),
    );
  }
}
