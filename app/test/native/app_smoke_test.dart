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
    // Port fermé : chaque appel réseau échoue vite.
    await saveServer(
      input: const ServerInput(
        id: 0,
        name: 'Maison',
        localUrl: 'https://127.0.0.1:9',
        authKind: AuthKindDto.none,
        remoteHeaders: [],
      ),
    );
  });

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
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final (name, size) in [('téléphone', const Size(412, 915)), ('tablette', const Size(1280, 800))]) {
    testWidgets('tous les onglets s\'affichent ($name)', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(const FrigateApp());
      await settle(tester);
      expect(find.text('Maison'), findsWidgets, reason: 'serveur chargé dans le titre');

      for (final tab in ['Review', 'Explore', 'Santé', 'Serveurs', 'Live']) {
        await tester.tap(find.text(tab).last);
        await settle(tester);
        expect(tester.takeException(), isNull, reason: 'onglet $tab');
      }
      // Hors ligne : Live propose de réessayer.
      expect(find.text('Réessayer'), findsOneWidget);

      // Démonte l'app : ses minuteries s'arrêtent avant la fin du test.
      await tester.pumpWidget(const SizedBox());
    });
  }
}
