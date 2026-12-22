// L'app entière contre un vrai Frigate (serveur de démo) : chaque onglet et sous-écran, avec les vraies données.
// Ignoré sans FRIGATE_DEMO. Serveur : tools/frigate-demo/start.sh, puis flutter test test/native/real_app_test.dart
@TestOn('linux')
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/main.dart';
import 'package:frigate_mobile/live.dart' show LivePlayerScreen;
import 'package:frigate_mobile/servers.dart' show uiPrefs;
import 'package:frigate_mobile/tv.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';
import 'package:material_ui/material_ui.dart';

import 'app_smoke_test.dart' show navTab;

final _url = Platform.environment['FRIGATE_DEMO'];
final _dir = Platform.environment['FRIGATE_DEMO_DIR'] ?? '.';

void main() {
  setUpAll(() async {
    if (_url == null) return;
    await RustLib.init(
      externalLibrary: ExternalLibrary.open(File('../target/debug/librust_lib_frigate_mobile.so').absolute.path),
    );
    final dir = await Directory.systemTemp.createTemp('frigate-demo-app');
    await initCore(dbPath: '${dir.path}/t.db', dataKey: List.filled(32, 7));
    await saveServer(
      input: ServerInput(
        id: 0,
        name: 'Démo',
        localUrl: _url,
        localTlsPin: await tlsFingerprint(url: _url!),
        authKind: AuthKindDto.frigate,
        username: 'admin',
        password: File('$_dir/admin.pw').readAsStringSync().trim(),
        remoteHeaders: const [],
      ),
    );
  });

  setUp(() {
    uiPrefs.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (call) async => switch (call.method) {
        'watching' || 'metered' => false,
        'batteryFree' => true,
        'timezone' => 'Europe/Paris',
        _ => null,
      },
    );
  });

  // Vrai réseau : plus de temps qu'avec le faux serveur.
  Future<void> settle(WidgetTester tester, [int rounds = 8]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    }
    await tester.pump();
  }

  /// Aucune erreur d'affichage. Seuls les lecteurs natifs (WebRTC, ExoPlayer), absents des tests, peuvent manquer.
  void clean(WidgetTester tester, String where) {
    for (Object? e = tester.takeException(); e != null; e = tester.takeException()) {
      if (e is MissingPluginException || e is UnimplementedError) continue;
      fail('$where : $e');
    }
  }

  for (final (name, size) in [('téléphone', const Size(412, 915)), ('tablette', const Size(1280, 800))]) {
    testWidgets('Tous les écrans sur un vrai Frigate ($name)', skip: _url == null, (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(const FrigateApp());
      await settle(tester, 12);

      Future<void> back() async {
        await tester.pageBack();
        await settle(tester);
      }

      Future<void> tap(Finder f, String where) async {
        expect(f, findsWidgets, reason: where);
        await tester.tap(f.first);
        await settle(tester);
        clean(tester, where);
      }

      // Live : les trois caméras et le groupe de Frigate.
      for (final cam in ['entree', 'rue', 'jardin']) {
        expect(find.text(cam), findsWidgets, reason: 'vignette $cam');
      }
      expect(find.text('exterieur'), findsOneWidget, reason: 'groupe Frigate');
      clean(tester, 'grille');
      await tap(find.text('exterieur'), 'groupe');
      expect(find.text('entree'), findsNothing, reason: 'groupe exterieur : rue et jardin');
      await tap(find.text('Toutes'), 'toutes les caméras');

      await tap(find.byTooltip('Écran mural'), 'écran mural');
      await tester.binding.handlePopRoute();
      await settle(tester);

      // Direct plein écran : onglets, puis sous-écrans du menu.
      await tap(find.text('entree'), 'direct');
      for (final tab in ['Événements', 'Chronologie', 'Détail']) {
        await tap(find.text(tab), 'direct › $tab');
      }
      for (final item in ['Réglages caméra', 'Enregistrements', 'Vue debug']) {
        await tap(find.byTooltip('Plus').last, 'menu du direct');
        await tap(find.text(item).last, 'direct › $item');
        if (item == 'Réglages caméra') {
          expect(find.text('Détection'), findsWidgets, reason: 'bascules de la caméra');
          await tester.tapAt(const Offset(200, 40)); // ferme la feuille
          await settle(tester);
        } else {
          await back();
        }
      }
      await tap(find.byTooltip('Plus').last, 'menu du direct');
      await tap(find.text('Garder les dernières minutes').last, 'garder les dernières minutes');
      expect(find.text('Les 5 dernières minutes'), findsOneWidget);
      await tester.tapAt(const Offset(200, 40));
      await settle(tester);
      await back();

      // Review : de vraies alertes, leur clip, mouvement, statistiques.
      await tap(navTab('Review'), 'Review');
      expect(find.textContaining('personne'), findsWidgets, reason: 'alertes de personnes');
      await tap(find.textContaining(RegExp('^(entree|jardin) · ')), 'clip de review');
      await back();
      await tap(find.byTooltip('Mouvement'), 'mouvement');
      await back();
      await tap(find.byTooltip('Statistiques'), 'statistiques');
      expect(find.text('Heures les plus actives'), findsOneWidget);
      expect(find.text('alertes'), findsOneWidget);
      await back();
      await tap(find.text('Détections'), 'détections');

      // Explore : un objet suivi, son parcours ; exports, visages, classification, chat.
      await tap(navTab('Explore'), 'Explore');
      await tap(find.textContaining(RegExp('^(entree|rue|jardin) · ')), 'objet suivi');
      expect(find.text('Parcours'), findsOneWidget);
      await back();
      await tap(find.byTooltip('Exports'), 'exports');
      await back();
      for (final item in ['Visages', 'Classification', 'Chat IA']) {
        await tap(find.byTooltip('Plus').last, 'menu Explore');
        await tap(find.text(item).last, 'Explore › $item');
        await back();
      }

      // Santé : version réelle, journaux, configuration.
      await tap(navTab('Santé'), 'Santé');
      expect(find.textContaining('Frigate 0.'), findsOneWidget);
      expect(find.textContaining('Hors ligne'), findsNothing, reason: 'les trois caméras tournent');
      await tap(find.byTooltip('Journaux'), 'journaux');
      await back();
      await tap(find.byTooltip('Configuration de Frigate'), 'configuration');
      await back();

      await tap(navTab('Réglages'), 'Réglages');
      expect(find.text('Démo'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  testWidgets('Android TV : tout à la télécommande (flèches, OK, retour)', skip: _url == null, (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester, 12);

    Future<void> key(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await settle(tester, 2);
    }

    // Descendre jusqu'à une vignette : son cadre de focus est visible, OK ouvre le direct.
    FocusRing? ring() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<FocusRing>();
    for (var i = 0; i < 12 && ring() == null; i++) {
      await key(LogicalKeyboardKey.arrowDown);
    }
    expect(ring(), isNotNull, reason: 'une vignette sélectionnée à la télécommande');
    final frame = find.ancestor(of: find.byWidget(ring()!.child), matching: find.byType(DecoratedBox)).first;
    expect(
      (tester.widget<DecoratedBox>(frame).decoration as BoxDecoration).border,
      isNotNull,
      reason: 'cadre de focus visible',
    );
    await key(LogicalKeyboardKey.select);
    expect(find.byType(LivePlayerScreen), findsOneWidget, reason: 'OK ouvre le direct');
    expect(find.byTooltip('Parler (interphone)'), findsNothing, reason: 'pas de micro sur une télé');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LivePlayerScreen), findsNothing, reason: 'Retour revient à la grille');
    clean(tester, 'télécommande');
    await tester.pumpWidget(const SizedBox());
  }, timeout: const Timeout(Duration(minutes: 3)));
}
