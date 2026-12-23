// Chaque écran dans chaque format : rien ne déborde, et pivoter en cours de route ne casse rien.
// Images pour relecture : SHOTS=/dossier flutter test --update-goldens test/native/layout_test.dart
@TestOn('linux')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/camera_groups.dart';
import 'package:frigate_mobile/chat.dart';
import 'package:frigate_mobile/classification.dart';
import 'package:frigate_mobile/classification_wizard.dart';
import 'package:frigate_mobile/config_editor.dart';
import 'package:frigate_mobile/debug.dart';
import 'package:frigate_mobile/explore.dart';
import 'package:frigate_mobile/faces.dart';
import 'package:frigate_mobile/false_alarms.dart';
import 'package:frigate_mobile/live.dart';
import 'package:frigate_mobile/logs.dart';
import 'package:frigate_mobile/main.dart';
import 'package:frigate_mobile/motion.dart';
import 'package:frigate_mobile/pair.dart';
import 'package:frigate_mobile/player.dart';
import 'package:frigate_mobile/push.dart';
import 'package:frigate_mobile/recordings.dart';
import 'package:frigate_mobile/review.dart';
import 'package:frigate_mobile/rules.dart';
import 'package:frigate_mobile/settings.dart';
import 'package:frigate_mobile/servers.dart';
import 'package:frigate_mobile/src/rust/api/browse.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';
import 'package:frigate_mobile/stats.dart';
import 'package:frigate_mobile/tv_install.dart';
import 'package:frigate_mobile/tv_popup.dart';
import 'package:frigate_mobile/tv.dart' show isTv;
import 'package:material_ui/material_ui.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'data_smoke_test.dart' show frigateApi, serve;

/// Vidéo factice de 60 s, en couleur unie.
class _Video extends VideoPlayerPlatform {
  var _n = 0;
  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async => _n++;
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => _n++;
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(seconds: 60),
      size: const Size(1280, 720),
    ),
  );
  @override
  Widget buildView(int playerId) => const ColoredBox(color: Color(0xFF3A6B4C));
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => buildView(0);
  @override
  Future<Duration> getPosition(int playerId) async => const Duration(seconds: 10);
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> play(int playerId) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(int playerId, bool preventsDisplaySleep) async {}
}

typedef Format = ({String name, Size size, double text, double keyboard, EdgeInsets bars});
const _portraitBars = EdgeInsets.only(top: 32, bottom: 24);
const _landscapeBars = EdgeInsets.fromLTRB(40, 24, 0, 24);
const formats = <Format>[
  (name: 'vertical', size: Size(412, 915), text: 1, keyboard: 0, bars: _portraitBars),
  (name: 'horizontal', size: Size(915, 412), text: 1, keyboard: 0, bars: _landscapeBars),
  (name: 'horizontal-petit-texte130', size: Size(640, 360), text: 1.3, keyboard: 0, bars: _landscapeBars),
  (name: 'petit-texte200', size: Size(360, 640), text: 2, keyboard: 0, bars: _portraitBars),
  (name: 'tablette', size: Size(1280, 800), text: 1, keyboard: 0, bars: EdgeInsets.only(top: 24, bottom: 24)),
  (name: 'tele', size: Size(960, 540), text: 1, keyboard: 0, bars: EdgeInsets.zero),
  // En dernier : une fenêtre qui se rétracte sous le clavier est encore en animation au format suivant.
  (name: 'horizontal-clavier', size: Size(915, 412), text: 1, keyboard: 200, bars: _landscapeBars),
];

/// Appuie jusqu'à ne plus bouger. Renvoie l'élément sélectionné s'il en restait d'autres plus loin : la
/// télécommande y est prisonnière.
Future<String?> _stuck(WidgetTester tester, LogicalKeyboardKey key) async {
  final down = key == LogicalKeyboardKey.arrowDown;
  (FocusNode?, int?, double?)? last;
  for (var i = 0; i < 80; i++) {
    await tester.sendKeyEvent(key);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 200));
    final now = FocusManager.instance.primaryFocus;
    // Dans un champ de plusieurs lignes, c'est d'abord le curseur qui avance.
    final caret = now?.context?.findAncestorStateOfType<EditableTextState>()?.textEditingValue.selection.extentOffset;
    // La liste avance quand le voisin n'est pas encore construit.
    final around = now?.context;
    final list = around == null ? null : Scrollable.maybeOf(around, axis: Axis.vertical)?.position;
    if ((now, caret, list?.pixels) != last) {
      last = (now, caret, list?.pixels);
      continue;
    }
    if (now == null || now is FocusScopeNode) return null; // rien à sélectionner
    final beyond = now.nearestScope!.traversalDescendants.where(
      (n) => n != now && (down ? n.rect.top >= now.rect.bottom : n.rect.bottom <= now.rect.top),
    );
    final left = down ? list?.extentAfter : list?.extentBefore;
    if ((left ?? 0) >= 1) return '${now.rect}, il reste $left à défiler';
    if (beyond.isEmpty) return null;
    String describe(FocusNode n) {
      final texts = <String>[];
      void visit(Element e) {
        if (e.widget case Text(:final data?)) texts.add(data);
        if (e.widget case Icon(:final icon?)) texts.add('icône ${icon.codePoint.toRadixString(16)}');
        e.visitChildren(visit);
      }

      n.context!.visitChildElements(visit);
      return '${n.context!.widget.runtimeType} $texts ${n.rect}';
    }

    return '${describe(now)}, avant ${beyond.take(3).map(describe).join(' ; ')}';
  }
  return null;
}

void main() {
  final lib = File('../target/debug/librust_lib_frigate_mobile.so');
  if (!lib.existsSync() || Process.runSync('which', ['openssl']).exitCode != 0) {
    test('formats', () {}, skip: 'il faut la bibliothèque native et openssl');
    return;
  }
  final shots = Platform.environment['SHOTS'];
  final only = Platform.environment['ONLY'];
  late HttpServer frigate;

  setUpAll(() async {
    final dir = await Directory.systemTemp.createTemp('frigate');
    final gen = await Process.run('openssl', [
      'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-subj', '/CN=127.0.0.1', //
      '-addext', 'subjectAltName=IP:127.0.0.1',
      '-keyout', '${dir.path}/key.pem', '-out', '${dir.path}/cert.pem',
    ]);
    expect(gen.exitCode, 0, reason: '${gen.stderr}');
    final ctx = SecurityContext()
      ..useCertificateChain('${dir.path}/cert.pem')
      ..usePrivateKey('${dir.path}/key.pem');
    final api = frigateApi(DateTime.now().millisecondsSinceEpoch / 1000);
    api['/api/porte/ptz/info'] = {
      'name': 'porte',
      'features': ['pt', 'zoom'],
      'presets': ['portail', 'allee', 'jardin'],
    };
    frigate = await serve(ctx, api, []);
    await RustLib.init(externalLibrary: ExternalLibrary.open(lib.absolute.path));
    await initCore(dbPath: '${dir.path}/t.db', dataKey: List.filled(32, 7));
    final url = 'https://127.0.0.1:${frigate.port}';
    await saveServer(
      input: ServerInput(
        id: 0,
        name: 'Maison',
        localUrl: url,
        localTlsPin: await tlsFingerprint(url: url),
        authKind: AuthKindDto.none,
        remoteHeaders: const [],
      ),
    );
    uiPrefs['alertsAsked'] = '1';
    VideoPlayerPlatform.instance = _Video();
    if (shots == null) return;
    const sdk = '/opt/flutter/bin/cache';
    const roboto = '$sdk/dart-sdk/bin/resources/devtools/assets/packages/devtools_app_shared/fonts/Roboto/Roboto';
    for (final (family, files) in [
      ('Roboto', ['$roboto-Regular.ttf', '$roboto-Medium.ttf', '$roboto-Bold.ttf']),
      ('MaterialIcons', ['$sdk/artifacts/material_fonts/MaterialIcons-Regular.otf']),
    ]) {
      final loader = FontLoader(family);
      for (final f in files) {
        loader.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
      }
      await loader.load();
    }
  });
  tearDownAll(() => frigate.close(force: true));

  Future<void> settle(WidgetTester tester, [int turns = 4]) async {
    for (var i = 0; i < turns; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    }
    await tester.pump(const Duration(milliseconds: 300));
  }

  void screen(
    String name,
    Widget Function(ServerView server, List<CameraView> cameras, ReviewView review, EventView event) build, {
    Future<void> Function(WidgetTester tester)? then,
  }) {
    for (final remote in [false, true]) {
      final title = remote ? 'telecommande $name' : name;
      testWidgets(title, skip: only != null && !RegExp(only).hasMatch(title), (tester) async {
        isTv = remote;
        addTearDown(() => isTv = false);
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          const MethodChannel('frigate/platform'),
          (call) async => switch (call.method) {
            'watching' || 'metered' => false,
            'batteryFree' || 'notificationsAllowed' => true,
            'timezone' => 'Europe/Paris',
            _ => null,
          },
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('FlutterWebRTC.Method'),
          (_) async => throw PlatformException(code: 'indisponible'),
        );
        messenger.setMockStreamHandler(
          const EventChannel('FlutterWebRTC.Event'),
          MockStreamHandler.inline(onListen: (_, _) {}),
        );
        final view = tester.view..devicePixelRatio = 1;
        addTearDown(view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        void use(Format f) {
          view.physicalSize = f.size;
          final b = f.bars;
          final bars = FakeViewPadding(left: b.left, top: b.top, right: b.right, bottom: b.bottom);
          view.viewPadding = bars;
          view.padding = f.keyboard > 0 ? FakeViewPadding(left: b.left, top: b.top) : bars;
          view.viewInsets = FakeViewPadding(bottom: f.keyboard);
          tester.platformDispatcher.textScaleFactorTestValue = f.text;
        }

        use(remote ? formats.firstWhere((f) => f.name == 'tele') : formats.first);
        final data = await tester.runAsync(() async {
          final server = (await listServers()).first;
          final cameras = await listCameras(serverId: server.id);
          final review = (await listReviews(
            serverId: server.id,
            severity: SeverityDto.alert,
            unreviewed: false,
            limit: 10,
          )).first;
          final event = (await listEvents(serverId: server.id, limit: 10)).first;
          return (server, cameras, review, event);
        });
        final (server, cameras, review, event) = data!;
        // Toutes les erreurs de mise en page, avec le format où elles arrivent.
        final problems = <String>[];
        var format = 'vertical';
        final previous = FlutterError.onError;
        FlutterError.onError = (d) => problems.add('$format : ${d.exceptionAsString().split('\n').first}');
        var shown = false;
        try {
          await tester.pumpWidget(FrigateApp(home: build(server, cameras, review, event)));
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await settle(tester);
          if (then != null) await then(tester);
          shown = find.byType(Text).evaluate().isNotEmpty;
          if (remote) {
            format = 'télé';
            for (final key in [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowUp]) {
              if (await _stuck(tester, key) case final where?) problems.add('bloqué (${key.debugName}) : $where');
            }
          }
          if (remote && shots != null) {
            await expectLater(find.byType(MaterialApp).first, matchesGoldenFile('$shots/telecommande/$name.png'));
          }
          for (final f in remote ? const <Format>[] : [...formats, formats.first]) {
            format = f.name;
            use(f);
            await settle(tester, 2);
            if (shots != null) {
              await expectLater(find.byType(MaterialApp).first, matchesGoldenFile('$shots/${f.name}/$name.png'));
            }
          }
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 5));
        } finally {
          FlutterError.onError = previous;
        }
        expect(shown, isTrue, reason: 'écran vide');
        expect(problems.toSet().join('\n'), isEmpty);
      });
    }
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f.first);
    await t.tap(f.first);
    await settle(t);
  }

  Future<void> tab(WidgetTester t, String label) => tap(
    t,
    find.descendant(
      of: find.byWidgetPredicate((w) => w is NavigationBar || w is NavigationRail),
      matching: find.text(label),
    ),
  );

  for (final label in ['Live', 'Review', 'Explore', 'Santé', 'Réglages']) {
    screen('onglet-$label', (_, _, _, _) => const Shell(), then: (t) => tab(t, label));
  }
  screen('direct', (s, c, _, _) => LivePlayerScreen(server: s, camera: c.first, cameras: c));
  screen(
    'direct-relecture',
    (s, c, _, _) => LivePlayerScreen(server: s, camera: c.last, cameras: c),
    then: (t) async {
      if (!isTv) return;
      for (var i = 0; i < 20; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      }
      await settle(t);
    },
  );
  screen(
    'direct-liste',
    (s, c, _, _) => LivePlayerScreen(server: s, camera: c.last, cameras: c),
    then: (t) async {
      if (!isTv) return;
      await tap(t, find.text('Événements'));
      bool onEvent() =>
          FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<ListTile>()?.onTap != null;
      expect(onEvent(), isTrue, reason: 'premier événement sélectionné');
      await t.binding.handlePopRoute();
      await settle(t);
      expect(find.byType(LivePlayerScreen), findsOneWidget, reason: 'Retour ferme la liste, pas le direct');
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'frise');
      await tap(t, find.text('Événements'));
    },
  );
  screen(
    'direct-ptz',
    (s, c, _, _) => LivePlayerScreen(server: s, camera: c.last, cameras: c),
    then: (t) => tap(t, find.byTooltip('Commandes PTZ')),
  );
  screen(
    'direct-menu',
    (s, c, _, _) => LivePlayerScreen(server: s, camera: c.first, cameras: c),
    then: (t) => tap(t, find.byTooltip('Plus')),
  );
  screen(
    'direct-reglages-camera',
    (s, c, _, _) => LivePlayerScreen(server: s, camera: c.last, cameras: c),
    then: (t) async {
      await tap(t, find.byTooltip('Plus'));
      await tap(t, find.text('Réglages caméra'));
    },
  );
  screen(
    'direct-dernieres-minutes',
    (s, c, _, _) => LivePlayerScreen(server: s, camera: c.first, cameras: c),
    then: (t) async {
      await tap(t, find.byTooltip('Plus'));
      await tap(t, find.text('Garder les dernières minutes'));
    },
  );
  screen(
    'direct-calendrier',
    (s, c, _, _) => LivePlayerScreen(server: s, camera: c.first, cameras: c),
    then: (t) => tap(t, find.byTooltip('Choisir le jour')),
  );
  screen(
    'grille-appui-long',
    (_, _, _, _) => const Shell(),
    then: (t) async {
      await t.longPress(find.text('porte').first);
      await settle(t);
    },
  );
  screen('mural', (s, c, _, _) => WallScreen(server: s, cameras: c));
  screen('organiser', (s, c, _, _) => ArrangeCameras(server: s, cameras: c));
  screen('debug', (s, c, _, _) => DebugScreen(server: s, camera: c.first));
  screen('groupes', (s, _, _, _) => CameraGroupsScreen(server: s));
  screen('groupes-edition', (s, _, _, _) => CameraGroupsScreen(server: s), then: (t) => tap(t, find.text('exterieur')));
  screen('review-clip', (s, _, r, _) => ClipPlayerScreen(server: s, review: r));
  testWidgets('clip à l\'horizontale : barres d\'Android masquées et flèche de retour', (tester) async {
    final modes = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (_) async => null,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setEnabledSystemUIMode') modes.add(call.arguments);
      return null;
    });
    final view = tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(412, 915);
    addTearDown(view.reset);
    await tester.pumpWidget(
      const FrigateApp(
        home: VodScreen(title: 'Clip', subtitle: 'porte', url: 'https://127.0.0.1/clip.mp4', hls: false),
      ),
    );
    await settle(tester, 2);
    expect(find.byTooltip('Plein écran'), findsOneWidget);
    expect(modes, isEmpty);
    view.physicalSize = const Size(915, 412);
    await settle(tester, 2);
    expect(modes, ['SystemUiMode.immersiveSticky']);
    expect(find.byTooltip('Plein écran'), findsNothing);
    expect(find.byType(BackButton), findsOneWidget);
    view.physicalSize = const Size(412, 915);
    await settle(tester, 2);
    expect(modes.last, 'SystemUiMode.edgeToEdge');
    expect(find.byType(BackButton), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
  screen('evenement', (s, _, _, e) => EventScreen(server: s, event: e));
  screen('exports', (s, _, _, _) => ExportsScreen(server: s));
  screen('enregistrements', (s, c, _, _) => RecordingsScreen(server: s, camera: c.last));
  screen('mouvement', (s, _, _, _) => MotionScreen(server: s));
  screen(
    'mouvement-recherche',
    (s, c, _, _) => MotionSearchScreen(
      server: s,
      camera: c.first,
      after: DateTime.now().millisecondsSinceEpoch / 1000 - 3600,
      before: DateTime.now().millisecondsSinceEpoch / 1000,
    ),
  );
  screen('statistiques', (s, _, _, _) => StatsScreen(server: s));
  screen('visages', (s, _, _, _) => FaceLibraryScreen(server: s));
  screen('visages-personne', (s, _, _, _) => FaceLibraryScreen(server: s), then: (t) => tap(t, find.text('Alice')));
  screen('classification', (s, _, _, _) => ClassificationScreen(server: s));
  screen(
    'classification-modele',
    (s, _, _, _) => ClassificationScreen(server: s),
    then: (t) => tap(t, find.text('portail')),
  );
  screen('classification-assistant', (s, _, _, _) => ClassificationWizard(server: s, existing: const []));
  screen('discussion', (s, _, _, _) => ChatScreen(server: s));
  screen('journaux', (s, _, _, _) => LogsScreen(server: s));
  screen('configuration', (s, _, _, _) => ConfigEditorScreen(server: s));
  screen('regles', (_, _, _, _) => const RulesScreen());
  for (final sheet in ['Montre', 'Boutons des notifications']) {
    screen(
      'regles-$sheet',
      (_, _, _, _) => const RulesScreen(),
      then: (t) async => isTv && find.text(sheet).evaluate().isEmpty ? null : tap(t, find.text(sheet)),
    );
  }
  screen('regle', (s, _, _, _) => RuleForm(servers: [s]));
  screen(
    'regle-heure',
    (s, _, _, _) => RuleForm(servers: [s]),
    then: (t) async {
      Future<void> bottom() async {
        for (var i = 0; i < 5; i++) {
          await t.drag(find.byType(ListView).first, const Offset(0, -900));
          await settle(t, 1);
        }
      }

      await bottom();
      await tap(t, find.text('Pas de notification pendant une plage'));
      await bottom();
      await tap(t, find.text('De 22:00'));
    },
  );
  // Alertes activées : les réglages qui n'apparaissent qu'alors.
  Widget watching() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (call) async => call.method == 'watching' || call.method == 'notificationsAllowed' ? true : null,
    );
    return const SettingsScreen();
  }

  screen('regle-alertes', (_, _, _, _) => watching());
  screen(
    'regle-veille',
    (_, _, _, _) => watching(),
    then: (t) async => isTv ? null : tap(t, find.text('Alertes en veille')),
  );
  screen(
    'regle-image',
    (s, _, _, _) => RuleForm(servers: [s]),
    then: (t) async {
      await t.scrollUntilVisible(find.text('Image'), 200, scrollable: find.byType(Scrollable).first);
      await tap(t, find.text('Image'));
    },
  );
  screen('regle-google', (s, _, _, _) => PushScreen(servers: [s]));
  screen('fausses-alertes', (s, _, _, _) => FalseAlarmsScreen(servers: [s]));
  screen('serveur-nouveau', (_, _, _, _) => const ServerForm());
  screen('serveur', (s, _, _, _) => ServerForm(server: s));
  screen('tv-installer', (_, _, _, _) => const TvInstallScreen());
  Widget popup() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (call) async => call.method == 'overlayAllowed' ? true : null,
    );
    return const TvPopupScreen();
  }

  screen('tv-fenetre', (_, _, _, _) => const TvPopupScreen());
  screen('tv-fenetre-reglages', (_, _, _, _) => popup());
  screen(
    'tv-fenetre-urgente',
    (_, _, _, _) => popup(),
    then: (t) => tap(t, find.text('Une autre fenêtre pour les urgences')),
  );
  screen('tv-qr', (_, _, _, _) => const TvPairScreen());
}
