// Test de fumée : l'app entière contre le vrai cœur Rust, avec un serveur injoignable.
// Parcourt les onglets en format téléphone puis tablette : aucune exception d'affichage attendue.
// Lancer : cargo build -p rust_lib_frigate_mobile && flutter test test/native
@TestOn('linux')
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/main.dart';
import 'package:frigate_mobile/tv.dart';
import 'package:frigate_mobile/src/rust/api/pair.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final lib = File('../target/debug/librust_lib_frigate_mobile.so');
  if (!lib.existsSync()) {
    test('app', () {}, skip: 'compiler d\'abord : cargo build -p rust_lib_frigate_mobile');
    return;
  }

  setUpAll(() async {
    await RustLib.init(externalLibrary: ExternalLibrary.open(lib.absolute.path));
    final dir = await Directory.systemTemp.createTemp('frigate');
    await initCore(dbPath: '${dir.path}/t.db', dataKey: List.filled(32, 7));
  });

  // Port fermé : chaque appel réseau échoue vite.
  Future<void> addServer() async {
    if ((await listServers()).isNotEmpty) return;
    await saveServer(
      input: const ServerInput(
        id: 0,
        name: 'Maison',
        localUrl: 'https://127.0.0.1:9',
        authKind: AuthKindDto.none,
        remoteHeaders: [],
      ),
    );
  }

  setUp(() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('frigate/platform'), (call) async {
      return switch (call.method) {
        'watching' || 'metered' => false,
        'batteryFree' => true,
        _ => null,
      };
    });
  });

  Future<void> settle(WidgetTester tester) async {
    // Les appels au cœur Rust sont de vrais futurs : on leur laisse le temps d'aboutir.
    // D'abord une image, comme sur l'appareil : les FutureBuilder s'abonnent avant la réponse.
    // 5 × 300 ms : laisse aussi finir les transitions de page d'Android.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    }
    await tester.pump();
  }

  testWidgets('premier lancement : accueil, ajout du serveur, puis ses caméras', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    expect(find.text('Bienvenue'), findsOneWidget);
    await tester.tap(find.text('Ajouter un serveur'));
    await settle(tester);
    expect(find.text('Nouveau serveur'), findsOneWidget);
    await tester.runAsync(addServer); // comme si le formulaire avait enregistré
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Bienvenue'), findsNothing, reason: 'liste des serveurs relue au retour');
    expect(find.text('Recevoir les alertes ?'), findsOneWidget, reason: 'proposé une fois, dès le premier serveur');
    await tester.tap(find.text('Annuler'));
    await settle(tester);
    expect(find.text('Maison'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (name, size) in [('téléphone', const Size(412, 915)), ('tablette', const Size(1280, 800))]) {
    testWidgets('tous les onglets s\'affichent ($name)', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3; // police agrandie
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.runAsync(addServer);

      await tester.pumpWidget(const FrigateApp());
      await settle(tester);
      expect(find.text('Maison'), findsWidgets, reason: 'serveur chargé dans le titre');

      for (final tab in ['Review', 'Explore', 'Santé', 'Réglages', 'Live']) {
        await tester.tap(navTab(tab));
        await settle(tester);
        expect(tester.takeException(), isNull, reason: 'onglet $tab');
      }
      // Hors ligne : Live propose de réessayer.
      expect(find.text('Réessayer'), findsOneWidget);

      // Démonte l'app : ses minuteries s'arrêtent avant la fin du test.
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('les sous-écrans s\'ouvrent et se ferment', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.3; // police agrandie
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.runAsync(addServer);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);

    Future<void> open(String tab, Finder button, {String? menuItem}) async {
      await tester.tap(navTab(tab));
      await settle(tester);
      await tester.tap(button.last);
      await settle(tester);
      if (menuItem != null) {
        await tester.tap(find.text(menuItem).last);
        await settle(tester);
      }
      expect(tester.takeException(), isNull, reason: '$tab › ${menuItem ?? button}');
      await tester.pageBack();
      await settle(tester);
    }

    await open('Live', find.byTooltip('Groupes de caméras'));
    await open('Review', find.byTooltip('Mouvement'));
    await open('Explore', find.byTooltip('Exports'));
    for (final item in ['Visages', 'Classification', 'Chat IA']) {
      await open('Explore', find.byTooltip('Plus'), menuItem: item);
    }
    await open('Santé', find.byTooltip('Configuration de Frigate'));
    await open('Réglages', find.text('Règles de notification'));
    await open('Réglages', find.text('Ajouter un serveur'));

    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('mises à jour : autorisation, puis vérification', (tester) async {
    await tester.runAsync(addServer);
    final calls = <String>[];
    var allowed = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'updateState' => {'allowed': allowed, 'silent': true},
          'allowUpdates' => allowed = true,
          'updateNow' => 'latest',
          _ => null,
        };
      },
    );
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(navTab('Réglages'));
    await settle(tester);
    await tester.scrollUntilVisible(
      find.text('Activer les mises à jour automatiques'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.text('Activer les mises à jour automatiques'));
    await tester.pump();
    await tester.tap(find.text('Activer les mises à jour automatiques'));
    expect(calls, contains('allowUpdates'));
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s); // retour de l'écran d'autorisation
    }
    await settle(tester);
    await tester.tap(find.text('Mises à jour automatiques'));
    await settle(tester);
    expect(find.text('VIGYNOX est à jour.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV configurée depuis le téléphone par QR code', (tester) async {
    await tester.runAsync(addServer);
    final before = (await tester.runAsync(listServers))!.length;
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);

    // TV : Réglages › « Configurer depuis le téléphone » affiche le QR code.
    await tester.tap(navTab('Réglages'));
    await settle(tester);
    expect(find.text('Verrouiller l\'application'), findsNothing, reason: 'pas de verrou sur une télé');
    expect(find.text('Fenêtres d\'alerte'), findsOneWidget);
    await tester.tap(find.text('Configurer depuis le téléphone'));
    await settle(tester);
    final qr = (tester.widget<QrImageView>(find.byType(QrImageView)).key! as ValueKey<String>).value;
    expect(qr, startsWith('vigynox://pair?h='));

    // Téléphone (même cœur ici) : envoie le serveur ; la TV l'enregistre et ferme l'écran.
    final phoneServer = (await tester.runAsync(listServers))!.first;
    await tester.runAsync(() => pairSend(serverId: phoneServer.id, qr: qr));
    await settle(tester);
    expect(find.byType(QrImageView), findsNothing, reason: 'écran fermé une fois le serveur reçu');
    expect(find.text('Serveur ajouté depuis le téléphone.'), findsOneWidget);
    expect((await tester.runAsync(listServers))!.length, before + 1);

    // Côté téléphone : ⋮ du serveur › « Envoyer vers une télé », scan, confirmation.
    isTv = false;
    final tvQr = (await tester.runAsync(pairStart))!;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (call) async => call.method == 'scanQr' ? tvQr : null,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(navTab('Réglages'));
    await settle(tester);
    final received = pairWait();
    await tester.tap(find.byTooltip('Plus').first);
    await settle(tester);
    await tester.tap(find.text('Envoyer vers une télé'));
    await settle(tester);
    expect(find.text('Envoyer vers la télé ?'), findsOneWidget);
    await tester.tap(find.text('Envoyer'));
    await settle(tester);
    await tester.runAsync(() => received);
    await settle(tester);
    expect(find.textContaining('est configuré sur la télé'), findsOneWidget);
    expect((await tester.runAsync(listServers))!.length, before + 2);
    await tester.pumpWidget(const SizedBox());
  });
}

/// Onglet de la barre de navigation (pas un texte identique ailleurs dans l'écran, comme les préférences).
Finder navTab(String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is NavigationBar || w is NavigationRail),
  matching: find.text(label),
);
