// Test de fumée avec données : un faux Frigate en HTTPS local (certificat auto-signé, épinglé
// comme le ferait l'utilisateur), puis l'app entière contre le vrai cœur Rust.
// Lancer : cargo build -p rust_lib_frigate_mobile && flutter test test/native
@TestOn('linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/false_alarms.dart';
import 'package:frigate_mobile/live.dart' show WallScreen;
import 'package:frigate_mobile/main.dart';
import 'package:frigate_mobile/servers.dart' show uiPrefs;
import 'package:frigate_mobile/rules.dart';
import 'package:frigate_mobile/settings.dart';
import 'package:frigate_mobile/timeline.dart';
import 'package:frigate_mobile/tv_popup.dart';
import 'package:frigate_mobile/src/rust/api/alerts.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';
import 'package:material_ui/material_ui.dart';

/// Réponses du faux Frigate, par chemin (la requête est ignorée).
Map<String, Object> frigateApi(double now) {
  final event = {
    'id': '1718000000.5-e1',
    'label': 'person',
    'camera': 'porte',
    'start_time': now - 600,
    'end_time': now - 580,
    'zones': ['allee'],
    'has_snapshot': true,
    'has_clip': true,
    'data': {'top_score': 0.82},
  };
  return {
    '/api/version': '0.19.0-abc',
    '/api/config': {
      'cameras': {
        'porte': {
          'live': {
            'streams': {'HD': 'porte'},
          },
          'zones': {'allee': {}},
          'objects': {
            'track': ['person', 'car'],
          },
        },
        'cour': {
          'objects': {
            'track': ['person'],
          },
        },
        'garage': {'enabled': false},
      },
      'face_recognition': {'enabled': true},
      'classification': {
        'custom': {'portail': {}},
      },
      'camera_groups': {
        'exterieur': {
          'cameras': ['porte', 'cour'],
          'icon': 'LuTrees',
          'order': 1,
        },
      },
    },
    '/api/stats': {
      'cameras': {
        'porte': {'camera_fps': 5.0, 'detection_fps': 1.2, 'skipped_fps': 0.8},
        'cour': {'camera_fps': 0.0},
        'garage': {'camera_fps': 0.0},
      },
      'detectors': {
        'coral': {'inference_speed': 8.5},
      },
      'service': {
        'version': '0.19.0-abc',
        'uptime': 3600,
        'storage': {
          '/media/frigate/recordings': {'total': 1000.0, 'used': 250.0},
        },
      },
    },
    '/api/stats/history': [
      for (var i = 0; i < 10; i++)
        {
          'cpu_usages': {
            'frigate.full_system': {'cpu': '${10 + i}', 'mem': '40'},
          },
          'detectors': {
            'coral': {'inference_speed': 8.0 + i / 10},
          },
          'service': {'last_updated': now - 150 + i * 15},
        },
    ],
    '/api/review': [
      {
        'id': '1718000000.5-r1',
        'camera': 'porte',
        'start_time': now - 600,
        'end_time': now - 580,
        'severity': 'alert',
        'has_been_reviewed': false,
        'data': {
          'detections': ['1718000000.5-e1'],
          'objects': ['person'],
          'zones': ['allee'],
        },
      },
      {
        'id': '1717990000.5-r2',
        'camera': 'cour',
        'start_time': now - 7200,
        'end_time': now - 7100,
        'severity': 'alert',
        'has_been_reviewed': true,
        'data': {
          'detections': <String>[],
          'objects': ['car'],
          'zones': <String>[],
        },
      },
    ],
    '/api/review/1718000000.5-r1': {
      'id': '1718000000.5-r1',
      'camera': 'porte',
      'start_time': now - 600,
      'severity': 'alert',
      'data': {
        'detections': ['1718000000.5-e1'],
        'objects': ['person'],
      },
    },
    '/api/events/1718000000.5-e1': event,
    '/api/review/summary': {
      'last24Hours': {'total_alert': 3, 'reviewed_alert': 1},
    },
    '/api/events': [event],
    '/api/event_ids': [event],
    '/api/timeline': [
      {
        'timestamp': now - 600,
        'class_type': 'visible',
        'data': {'label': 'person'},
      },
      {
        'timestamp': now - 595,
        'class_type': 'entered_zone',
        'data': {
          'label': 'person',
          'zones': ['allee'],
        },
      },
      {
        'timestamp': now - 580,
        'class_type': 'gone',
        'data': {'label': 'person'},
      },
    ],
    '/api/faces': {
      'Alice': ['alice-1.webp'],
      'train': ['1718000000.5-person-0.91.webp'],
    },
    '/api/classification/portail/dataset': {
      'categories': {
        'ouvert': ['o-1.webp'],
        'ferme': <String>[],
      },
    },
    '/api/classification/portail/train': ['p-1718000000.5-ouvert-0.8.webp'],
    '/api/review/activity/motion': [
      for (var i = 0; i < 20; i++) {'start_time': now - 1200 + i * 60, 'motion': (i * 7) % 50, 'camera': 'porte,cour'},
    ],
    '/api/porte/recordings/summary': [
      {'day': DateTime.now().toIso8601String().substring(0, 10), 'events': 1, 'hours': <Object>[]},
    ],
    '/api/recordings/storage': {
      'porte': {'usage': 2048.0, 'bandwidth': 300.0, 'usage_percent': 20.0},
      'cour': {'usage': 0, 'bandwidth': 0},
    },
    'camera_activity': {
      'porte': {
        'config': {'enabled': true, 'detect': true, 'record': false, 'snapshots': true},
        'objects': [
          {'label': 'person', 'stationary': false},
          {'label': 'car', 'stationary': true},
        ],
      },
    },
    '/api/exports': [
      {
        'id': 'porte_x1',
        'camera': 'porte',
        'name': 'Visite',
        'date': now - 3600,
        'video_path': '/media/frigate/exports/porte_x1.mp4',
        'thumb_path': '/media/frigate/exports/porte_x1.webp',
        'in_progress': false,
        'export_case': 'c1',
      },
      {'id': 'cour_x2', 'camera': 'cour', 'name': '', 'date': now - 60, 'in_progress': true},
    ],
    '/api/cases': [
      {'id': 'c1', 'name': 'Livraisons', 'description': 'Colis'},
    ],
    '/api/logs/frigate': {
      'totalLines': 900,
      'lines': [
        '2026-12-17 07:00:00.000000000  [2026-12-17 07:00:00] frigate.app INFO    : Starting Frigate',
        '2026-12-17 07:00:05.000000000  [2026-12-17 07:00:05] watchdog.cour ERROR   : No frames received from cour',
      ],
    },
    '/api/config/raw': jsonEncode('mqtt:\n  enabled: false\ncameras:\n  porte: {}\n'),
  };
}

/// Faux Frigate. Avec [login], tout sauf `/api/login` exige le cookie posé par une connexion réussie.
Future<HttpServer> serve(
  SecurityContext ctx,
  Map<String, Object> api,
  List<String> requests, {
  bool login = false,
}) async {
  final server = await HttpServer.bindSecure('127.0.0.1', 0, ctx);
  server.listen((req) async {
    requests.add(req.uri.path);
    if (req.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
      // Commandes temps réel : enregistrées ; `onConnect` reçoit l'état des bascules.
      final ws = await WebSocketTransformer.upgrade(req);
      ws.listen((m) {
        final msg = jsonDecode(m as String) as Map<String, dynamic>;
        requests.add('WS ${msg['topic']} ${msg['payload']}');
        if (msg['topic'] == 'onConnect') {
          ws.add(jsonEncode({'topic': 'camera_activity', 'payload': jsonEncode(api['camera_activity'])}));
        }
      });
      return;
    }
    final res = req.response;
    if (login && req.uri.path == '/api/login') {
      final creds = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
      final ok = creds['user'] == 'admin' && creds['password'] == 'bon';
      res.statusCode = ok ? 200 : 401;
      if (ok) res.headers.add('set-cookie', 'frigate_token=ok; Path=/; HttpOnly; Secure');
      res.write(jsonEncode({'message': ok ? 'ok' : 'refusé'}));
      return res.close();
    }
    if (login && !req.cookies.any((c) => c.name == 'frigate_token' && c.value == 'ok')) {
      res.statusCode = 401;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'message': 'Unauthorized'}));
      return res.close();
    }
    if (req.method != 'GET') {
      // Écritures : enregistrées avec leur corps, toujours acceptées.
      final text = await utf8.decoder.bind(req).join();
      requests.add('${req.method} ${req.uri.path} $text');
      // Comme Frigate quand la configuration ne se valide pas.
      final refused = text.contains('erreur:');
      res.statusCode = refused ? 400 : 200;
      res.headers.contentType = ContentType.json;
      res.write(
        jsonEncode({
          'success': !refused,
          'message': refused ? 'Line 1: erreur -> champ inconnu' : 'ok',
          // Création d'un événement manuel : Frigate rend son identifiant.
          if (req.uri.path.endsWith('/create')) 'event_id': '1718000100.0-manuel',
        }),
      );
      return res.close();
    }
    final body = api[req.uri.path];
    res.statusCode = body == null ? 404 : 200;
    if (body is String) {
      res.write(body);
    } else {
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(body ?? {'message': 'inconnu'}));
    }
    await res.close();
  });
  return server;
}

void main() {
  final lib = File('../target/debug/librust_lib_frigate_mobile.so');
  final openssl = Process.runSync('which', ['openssl']).exitCode == 0;
  if (!lib.existsSync() || !openssl) {
    test('app avec données', () {}, skip: 'il faut la bibliothèque native et openssl');
    return;
  }

  late HttpServer frigate, secured; // le second exige un compte Frigate (admin / bon)
  final requests = <String>[];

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
    frigate = await serve(ctx, api, requests);
    secured = await serve(ctx, api, requests, login: true);

    await RustLib.init(externalLibrary: ExternalLibrary.open(lib.absolute.path));
    await initCore(dbPath: '${dir.path}/t.db', dataKey: List.filled(32, 7));
    final url = 'https://127.0.0.1:${frigate.port}';
    // Comme l'utilisateur : empreinte lue, puis épinglée.
    final pin = await tlsFingerprint(url: url);
    await saveServer(
      input: ServerInput(
        id: 0,
        name: 'Maison',
        localUrl: url,
        localTlsPin: pin,
        authKind: AuthKindDto.none,
        remoteHeaders: const [],
      ),
    );
  });

  tearDownAll(() async {
    await frigate.close(force: true);
    await secured.close(force: true);
  });

  setUp(() {
    uiPrefs['alertsAsked'] = '1'; // proposition du premier serveur déjà vue : testée dans app_smoke_test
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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    }
    await tester.pump();
  }

  testWidgets('les écrans affichent les données de Frigate', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Police agrandie (réglage d'accessibilité courant) : aucun débordement toléré.
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);

    // Live : caméras du tableau de bord (pas la désactivée) et groupe Frigate.
    expect(find.text('porte'), findsWidgets);
    expect(find.text('cour'), findsWidgets);
    expect(find.text('garage'), findsNothing);
    expect(find.text('exterieur'), findsOneWidget);
    // Objets en mouvement : la personne, pas la voiture garée.
    expect(find.text('personne'), findsOneWidget);
    expect(find.text('voiture'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('porte, en ce moment : personne')), findsOneWidget);
    // Badge : 3 alertes dont 1 vue.
    expect(find.text('2'), findsOneWidget);
    // État de la caméra d'après les statistiques : cour ne reçoit plus d'image.
    expect(find.text('Pas d\'image'), findsOneWidget);
    // Deux caméras par ligne, puis retour à une.
    final oneColumn = tester.getSize(find.text('porte').first);
    await tester.tap(find.byTooltip('Deux caméras par ligne'));
    await settle(tester);
    expect(find.byTooltip('Une caméra par ligne'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('cour')).dy,
      tester.getTopLeft(find.text('porte').first).dy,
      reason: 'même ligne',
    );
    await tester.tap(find.byTooltip('Une caméra par ligne'));
    await settle(tester);
    expect(tester.getSize(find.text('porte').first), oneColumn);
    // Écran mural : toutes les caméras sans défilement ; toucher en agrandit une.
    await tester.tap(find.byTooltip('Écran mural'));
    await settle(tester);
    expect(find.byType(WallScreen), findsOneWidget);
    await tester.tap(find.text('cour').last);
    await settle(tester);
    expect(find.text('porte'), findsNothing, reason: 'cour seule');
    await tester.tap(find.text('cour').last);
    await settle(tester);
    expect(find.text('porte'), findsOneWidget);
    await tester.binding.handlePopRoute(); // geste retour (pas de barre en mode mural)
    await settle(tester);

    await tester.tap(find.text('Review').last);
    await settle(tester);
    expect(find.textContaining('personne'), findsWidgets, reason: 'carte de la review');
    // Statistiques : calculées à partir des reviews (le faux serveur renvoie les mêmes pour les deux types).
    await tester.tap(find.byTooltip('Statistiques'));
    await settle(tester);
    expect(find.text('Heures les plus actives'), findsOneWidget);
    expect(find.text('4'), findsOneWidget, reason: 'alertes');
    await tester.drag(find.byType(ListView).last, const Offset(0, -1500));
    await settle(tester);
    expect(find.text('voiture'), findsOneWidget, reason: 'classement des objets');
    expect(tester.takeException(), isNull);
    await tester.pageBack();
    await settle(tester);

    await tester.tap(find.text('Explore').last);
    await settle(tester);
    await tester.tap(find.textContaining('porte · ').first); // vignette, pas la puce de filtre
    await settle(tester);
    expect(find.text('Parcours'), findsOneWidget);
    expect(find.text('Entre dans allee'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);

    await tester.tap(find.text('Santé').last);
    await settle(tester);
    expect(find.text('Frigate 0.19.0-abc'), findsOneWidget);
    expect(find.text('Hors ligne : cour'), findsOneWidget, reason: 'garage est désactivée, pas en panne');
    expect(find.text('désactivée'), findsOneWidget);
    expect(find.textContaining('5,0 i/s · détection 1,2 i/s · 0,8 i/s sautées (détecteur saturé)'), findsOneWidget);
    expect(find.textContaining('Historique'), findsOneWidget);
    await tester.drag(find.byType(ListView).last, const Offset(0, -2000));
    await settle(tester);
    expect(find.text('2,0 Go · 300 Mo par heure'), findsOneWidget, reason: 'stockage par caméra');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    expect(requests, containsAll(['/api/config', '/api/stats', '/api/review', '/api/timeline']));
  });

  testWidgets('les sous-écrans affichent les données', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);

    Future<void> back() async {
      expect(tester.takeException(), isNull);
      await tester.pageBack();
      await settle(tester);
    }

    await tester.tap(find.byTooltip('Groupes de caméras'));
    await settle(tester);
    expect(find.text('exterieur'), findsOneWidget);
    expect(find.text('porte, cour'), findsOneWidget);
    await back();

    await tester.tap(find.text('Explore').last);
    await settle(tester);
    await tester.tap(find.byTooltip('Exports'));
    await settle(tester);
    expect(find.text('Livraisons'), findsWidgets, reason: 'dossier');
    expect(find.textContaining('cour'), findsWidgets, reason: 'export hors dossier');
    await back();

    for (final (item, expected) in [('Visages', 'Alice'), ('Classification', 'portail')]) {
      await tester.tap(find.byTooltip('Plus').last);
      await settle(tester);
      await tester.tap(find.text(item).last);
      await settle(tester);
      expect(find.text(expected), findsWidgets, reason: item);
      if (item == 'Classification') {
        await tester.tap(find.text('portail').last);
        await settle(tester);
        expect(find.textContaining('ouvert'), findsWidgets, reason: 'catégorie du modèle');
        await back();
      }
      await back();
    }

    await tester.tap(find.text('Review').last);
    await settle(tester);
    await tester.tap(find.byTooltip('Mouvement'));
    await settle(tester);
    await back();

    await tester.tap(find.text('Santé').last);
    await settle(tester);
    await tester.tap(find.byTooltip('Configuration de Frigate'));
    await settle(tester);
    expect(find.textContaining('mqtt:'), findsOneWidget);
    await back();
    await tester.tap(find.byTooltip('Journaux'));
    await settle(tester);
    expect(find.text('2 dernières lignes sur 900'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'error');
    await tester.pump();
    expect(find.textContaining('No frames received'), findsOneWidget);
    expect(find.textContaining('Starting Frigate'), findsNothing, reason: 'filtrée');
    await tester.tap(find.text('nginx'));
    await settle(tester);
    expect(find.textContaining('404'), findsWidgets, reason: 'journal absent du faux Frigate : erreur affichée');
    await back();

    await tester.tap(find.text('Réglages').last);
    await settle(tester);
    await tester.tap(find.text('Règles de notification'));
    await settle(tester);
    await back();
    await tester.tap(find.text('Maison').last);
    await settle(tester);
    expect(find.textContaining('127.0.0.1'), findsWidgets, reason: 'fiche du serveur');
    await back();

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('ajout d\'un serveur avec compte Frigate : refus puis connexion', (tester) async {
    final before = {for (final s in (await tester.runAsync(listServers))!) s.id};
    addTearDown(
      () => tester.runAsync(() async {
        for (final s in await listServers()) {
          if (!before.contains(s.id)) await deleteServer(id: s.id); // sinon les tests suivants ont deux serveurs
        }
      }),
    );
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(find.text('Réglages').last);
    await settle(tester);
    await tester.tap(find.text('Ajouter un serveur'));
    await settle(tester);

    Finder field(String label) => find.widgetWithText(TextFormField, label).first;
    await tester.enterText(field('Nom'), 'Bureau');
    await tester.enterText(field('URL locale (facultatif)'), 'https://127.0.0.1:${secured.port}');
    await tester.pump();
    // Certificat auto-signé : l'utilisateur compare l'empreinte puis lui fait confiance.
    await tester.tap(find.byTooltip('Faire confiance au certificat'));
    await settle(tester);
    await tester.tap(find.text('Faire confiance'));
    await settle(tester);
    await tester.enterText(field('Identifiant'), 'admin');
    await tester.enterText(field('Mot de passe'), 'faux');

    Future<void> save() async {
      await tester.ensureVisible(find.text('Enregistrer et tester'));
      await tester.pump();
      await tester.tap(find.text('Enregistrer et tester'));
      await settle(tester);
    }

    await save();
    expect(find.text('Identifiant ou mot de passe refusé.'), findsOneWidget);
    expect(find.text('Enregistrer et tester'), findsOneWidget, reason: 'on reste sur le formulaire');

    await tester.enterText(field('Mot de passe'), 'bon');
    await tester.pump(const Duration(seconds: 5)); // le message d'erreur s'efface et libère le bouton
    await settle(tester);
    await save();
    expect(find.textContaining('Connecté à Frigate 0.19.0'), findsOneWidget);
    expect(find.text('Bureau'), findsWidgets, reason: 'nouvelle fiche dans la liste');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Review : sélection puis « Marquer comme vues » écrit dans Frigate', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(find.text('Review').last);
    await settle(tester);

    await tester.longPress(find.textContaining('person').last);
    await settle(tester);
    expect(find.text('1 sélectionnée'), findsOneWidget);
    await tester.tap(find.byTooltip('Marquer comme vues'));
    await settle(tester);
    expect(find.text('Marquée comme vue'), findsOneWidget);
    expect(find.text('1 sélectionnée'), findsNothing, reason: 'sélection vidée');
    final write = requests.lastWhere((r) => r.startsWith('POST /api/reviews/viewed'));
    expect(jsonDecode(write.split(' ').skip(2).join(' ')), {
      'ids': ['1718000000.5-r1'],
      'reviewed': true,
    });

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Explore : changer le sous-libellé écrit dans Frigate', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(find.text('Explore').last);
    await settle(tester);
    await tester.tap(find.textContaining('porte · ').first);
    await settle(tester);

    await tester.tap(find.byTooltip('Changer le sous-libellé'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'Alice');
    await tester.tap(find.text('Enregistrer'));
    await settle(tester);
    expect(find.text('Sous-libellé enregistré'), findsOneWidget);
    final write = requests.lastWhere((r) => r.startsWith('POST /api/events/1718000000.5-e1/sub_label'));
    expect(jsonDecode(write.split(' ').skip(2).join(' ')), {'subLabel': 'Alice'});
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Exports : renommer puis supprimer écrit dans Frigate', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(find.text('Explore').last);
    await settle(tester);
    await tester.tap(find.byTooltip('Exports'));
    await settle(tester);
    if (find.text('Visite').evaluate().isEmpty) {
      await tester.tap(find.text('Livraisons').last);
      await settle(tester);
    }
    Future<void> menu(String item) async {
      await tester.tap(find.descendant(of: find.widgetWithText(ListTile, 'Visite'), matching: find.byTooltip('Plus')));
      await settle(tester);
      await tester.tap(find.text(item).last);
      await settle(tester);
    }

    await menu('Renommer');
    await tester.enterText(find.byType(TextField).last, 'Colis du jour');
    await tester.tap(find.text('Renommer').last);
    await settle(tester);
    expect(find.text('Export renommé'), findsOneWidget);
    var write = requests.lastWhere((r) => r.startsWith('PATCH /api/export/porte_x1/rename'));
    expect(jsonDecode(write.split(' ').skip(2).join(' ')), {'name': 'Colis du jour'});

    await menu('Supprimer');
    await tester.tap(find.text('Supprimer').last);
    await settle(tester);
    expect(find.text('Export supprimé'), findsOneWidget);
    write = requests.lastWhere((r) => r.startsWith('POST /api/exports/delete'));
    expect(jsonDecode(write.split(' ').skip(2).join(' ')), {
      'ids': ['porte_x1'],
    });
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Live : couper la détection envoie la commande à Frigate', (tester) async {
    // Pas de WebRTC natif en test : le lecteur passe au repli MP4, comme derrière Pangolin.
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('FlutterWebRTC.Event'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(find.text('porte').first);
    await settle(tester);
    // Chronologie des dernières heures sous le direct.
    expect(find.bySemanticsLabel(RegExp('Chronologie : toucher un instant')), findsOneWidget);
    expect(find.textContaining('Activité indisponible'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('^(Connexion|Interrompu)')),
      findsOneWidget,
      reason: 'pas de vidéo ici : pas « Direct »',
    );
    // Enregistrer : événement manuel dans Frigate, durée sur la vidéo, puis arrêt.
    await tester.tap(find.byTooltip('Enregistrer'));
    await settle(tester);
    expect(requests, contains(startsWith('POST /api/events/porte/manual/create')));
    expect(find.bySemanticsLabel('Enregistrement en cours'), findsOneWidget);
    await tester.tap(find.byTooltip('Arrêter l\'enregistrement'));
    await settle(tester);
    expect(requests, contains(startsWith('PUT /api/events/1718000100.0-manuel/end')));
    expect(find.bySemanticsLabel('Enregistrement en cours'), findsNothing);
    // Calendrier : les jours enregistrés, puis annuler.
    await tester.tap(find.byTooltip('Choisir le jour'));
    await settle(tester);
    expect(find.text('Jour de la chronologie'), findsOneWidget);
    expect(requests, contains('/api/porte/recordings/summary'));
    await tester.tapAt(const Offset(5, 5)); // hors du dialogue
    await settle(tester);
    // Onglets sous le direct : liste des événements, filtre Type.
    await tester.tap(find.text('Événements'));
    await settle(tester);
    expect(find.widgetWithText(ListTile, 'personne'), findsWidgets);
    await tester.tap(find.byTooltip('Filtre Type'));
    await settle(tester);
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<int>, 'Détections'));
    await settle(tester);
    expect(find.text('Aucun événement sur la période'), findsOneWidget, reason: 'que des alertes');
    await tester.tap(find.byTooltip('Filtre Type'));
    await settle(tester);
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<int>, 'Toutes'));
    await settle(tester);
    // Détail en direct : pas d'événement à l'instant, le précédent est proposé.
    await tester.tap(find.text('Détail'));
    await settle(tester);
    expect(find.text('Aucun événement à cet instant.'), findsOneWidget);
    expect(find.textContaining('Précédent · '), findsOneWidget);
    expect(find.textContaining('Suivant · '), findsNothing, reason: 'rien après le direct');
    await tester.tap(find.text('Chronologie'));
    await settle(tester);
    // Zoom : deux fois plus de pixels par minute.
    final chrono = find.bySemanticsLabel(RegExp('Chronologie : toucher un instant'));
    // Hauteur utile : la frise a une marge d'une hauteur visible (moitié en haut, moitié en bas).
    final view = tester.getSize(find.byType(SingleChildScrollView).last).height;
    final before = tester.getSize(chrono).height - view;
    await tester.tap(find.byTooltip('Zoomer la chronologie'));
    await tester.pump();
    expect(tester.getSize(chrono).height - view, closeTo(before * 2, 1));
    await tester.tap(find.byTooltip('Dézoomer la chronologie'));
    await tester.pump();
    // Tablette en paysage : la chronologie passe à droite de la vidéo.
    tester.view.physicalSize = const Size(960, 640);
    await settle(tester);
    final side = tester.getRect(find.bySemanticsLabel(RegExp('Chronologie : toucher un instant')));
    expect(side.left, greaterThan(550), reason: 'à droite');
    expect(find.byTooltip('Événements'), findsOneWidget, reason: 'onglets aussi en paysage (icônes)');
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(412, 915);
    await settle(tester);
    await tester.tap(find.byTooltip('Plus').last);
    await settle(tester);
    await tester.tap(find.text('Réglages caméra'));
    await settle(tester);
    expect(find.text('Réglages · porte'), findsOneWidget);
    final detect = find.widgetWithText(SwitchListTile, 'Détection');
    expect(tester.widget<SwitchListTile>(detect).value, isTrue);
    expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Enregistrement')).value, isFalse);
    await tester.tap(detect);
    await settle(tester);
    expect(find.text('Détection : désactivé'), findsOneWidget);
    expect(requests, contains('WS porte/detect/set OFF'));
    await tester.tapAt(const Offset(10, 10)); // ferme la feuille des réglages
    await settle(tester);

    // Toucher la frise (une heure plus tôt) revoit l'enregistrement à la place du direct, sur place.
    // Curseur au milieu de la partie visible, sur l'heure actuelle : 100 px plus bas, 25 min plus tôt.
    final strip = tester.getRect(find.byType(SingleChildScrollView).last);
    await tester.tapAt(Offset(strip.center.dx, strip.center.dy + 100));
    await settle(tester);
    expect(find.byTooltip('Retour au direct'), findsOneWidget);
    expect(find.text('Réglages · porte'), findsNothing);
    await tester.tap(find.byTooltip('Retour au direct'));
    await settle(tester);
    expect(find.byTooltip('Retour au direct'), findsNothing, reason: 'direct relancé');
    // Comme Tender : depuis le direct, faire défiler la frise sous le curseur fixe revoit l'instant atteint,
    // la remonter tout en haut revient au direct.
    await tester.dragFrom(strip.center, const Offset(0, -200));
    await settle(tester);
    expect(find.byTooltip('Retour au direct'), findsOneWidget, reason: 'revue à l\'instant sous le curseur');
    await tester.dragFrom(strip.center, const Offset(0, 3000));
    await settle(tester);
    expect(find.byTooltip('Retour au direct'), findsNothing, reason: 'remontée en haut : direct');
    // Toucher un événement de la liste le revoit, avec le jour et l'heure sur la vidéo.
    await tester.tap(find.text('Événements'));
    await settle(tester);
    await tester.tap(find.widgetWithText(ListTile, 'personne').first);
    await settle(tester);
    expect(find.byTooltip('Retour au direct'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp("^Aujourd'hui · ")), findsOneWidget);
    // En revue, faire défiler la frise (vers le passé) déplace la lecture à l'instant du milieu.
    String stamp() => tester.getSemantics(find.bySemanticsLabel(RegExp("^Aujourd'hui · "))).label;
    final played = stamp();
    await tester.tap(find.text('Chronologie'));
    await settle(tester);
    // La frise est plus haute que l'écran : glisser depuis sa partie visible.
    await tester.dragFrom(tester.getCenter(find.byType(SingleChildScrollView).last), const Offset(0, -300));
    await settle(tester);
    expect(stamp(), isNot(played));
    expect(find.byTooltip('Retour au direct'), findsOneWidget);
    // Bandeau des caméras sous la vidéo : toucher une autre caméra l'ouvre à la place.
    await tester.tap(find.bySemanticsLabel('Caméra cour'));
    await settle(tester);
    expect(find.bySemanticsLabel('Caméra cour'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Caméra cour')),
      isSemantics(isSelected: true),
      reason: 'caméra cour affichée',
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Configuration : refus de Frigate affiché, puis enregistrement', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(find.text('Santé').last);
    await settle(tester);
    await tester.tap(find.byTooltip('Configuration de Frigate'));
    await settle(tester);
    final field = find.byType(TextField).last;

    await tester.enterText(field, 'erreur: 1\n');
    await tester.pump();
    expect(find.text('Configuration •'), findsOneWidget);
    await tester.tap(find.byTooltip('Enregistrer'));
    await settle(tester);
    expect(find.text('Configuration refusée'), findsOneWidget);
    expect(find.textContaining('champ inconnu'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await settle(tester);
    expect(find.text('Configuration •'), findsOneWidget, reason: 'le texte refusé reste à corriger');

    await tester.enterText(field, 'mqtt:\n  enabled: true\n');
    await tester.pump();
    await tester.tap(find.byTooltip('Enregistrer'));
    await settle(tester);
    expect(find.text('Enregistré : effet au prochain redémarrage'), findsOneWidget);
    expect(find.text('Configuration'), findsOneWidget, reason: 'plus de modification en attente');
    expect(requests, contains('POST /api/config/save mqtt:\n  enabled: true\n'));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Review : enchaîner les clips avec « Review suivante »', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(find.text('Review').last);
    await settle(tester);
    await tester.tap(find.textContaining('porte · ').first);
    await settle(tester);
    expect(find.textContaining('porte · '), findsWidgets, reason: 'clip de la première review');

    await tester.tap(find.byTooltip('Review suivante'));
    await settle(tester);
    expect(find.textContaining('cour · '), findsWidgets, reason: 'clip de la suivante');
    expect(find.byTooltip('Marquer comme non vue'), findsOneWidget, reason: 'état « vue » de la suivante');

    await tester.tap(find.byTooltip('Review suivante'));
    await settle(tester);
    expect(find.text('Plus de review dans la liste chargée'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Grille : appui long, masquer puis annuler, organiser, glisser entre caméras', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    expect(find.text('cour'), findsOneWidget);

    await tester.longPress(find.text('cour'));
    await settle(tester);
    await tester.tap(find.text('Masquer de la grille'));
    await settle(tester);
    expect(find.text('cour'), findsNothing, reason: 'masquée');
    await tester.tap(find.text('Annuler'));
    await settle(tester);
    expect(find.text('cour'), findsOneWidget, reason: 'annulé');

    // Organiser : porte avant cour, puis cour masquée.
    final before = tester.getTopLeft(find.text('cour')).dy < tester.getTopLeft(find.text('porte').first).dy;
    await tester.tap(find.byTooltip('Organiser la grille'));
    await settle(tester);
    await tester.tap(find.widgetWithText(CheckboxListTile, 'cour'));
    await settle(tester);
    await tester.pageBack();
    await settle(tester);
    expect(find.text('cour'), findsNothing);
    await tester.tap(find.byTooltip('Organiser la grille'));
    await settle(tester);
    await tester.tap(find.text('Ordre de Frigate'));
    await settle(tester);
    await tester.pageBack();
    await settle(tester);
    expect(find.text('cour'), findsOneWidget);
    expect(tester.getTopLeft(find.text('cour')).dy < tester.getTopLeft(find.text('porte').first).dy, before);

    // Direct : glisser vers la gauche passe à la caméra suivante.
    await tester.tap(find.text('cour'));
    await settle(tester);
    expect(find.descendant(of: find.byTooltip('Changer de caméra'), matching: find.text('cour')), findsOneWidget);
    await tester.flingFrom(const Offset(300, 250), const Offset(-250, 0), 1000);
    await settle(tester);
    expect(
      find.descendant(of: find.byTooltip('Changer de caméra'), matching: find.text('porte')),
      findsOneWidget,
      reason: 'caméra suivante',
    );
    tester.takeException(); // plugin WebRTC absent en test : exception attendue
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Préférences : thème, son du direct', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const FrigateApp());
    await settle(tester);
    await tester.tap(find.text('Réglages').last);
    await settle(tester);
    await tester.scrollUntilVisible(find.text('Sombre'), 200, scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.text('Sombre'));
    await settle(tester);
    await tester.tap(find.text('Sombre'));
    await settle(tester);
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.dark);
    await tester.tap(find.text('Système'));
    await settle(tester);
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.system);
    await tester.ensureVisible(find.text('Son du direct activé'));
    await tester.pump();
    await tester.tap(find.text('Son du direct activé'));
    await settle(tester);
    expect(uiPrefs['liveSound'], '1');
    await tester.tap(find.text('Son du direct activé'));
    await settle(tester);
    expect(uiPrefs['liveSound'], isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Fausse alerte signalée, puis seuil conseillé appliqué dans Frigate', (tester) async {
    tester.view.physicalSize = const Size(412, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final server = (await tester.runAsync(listServers))!.firstWhere((s) => s.name == 'Maison');
    await tester.runAsync(() => markFalseAlarm(serverId: server.id, reviewId: '1718000000.5-r1'));
    expect(requests.last, contains('/api/reviews/viewed'), reason: 'aussi marquée vue');
    await tester.pumpWidget(MaterialApp(home: FalseAlarmsScreen(servers: [server])));
    await settle(tester);
    expect(find.textContaining('score jusqu\'à 82 %'), findsOneWidget);
    expect(find.textContaining('Aucune vraie détection récente'), findsOneWidget, reason: 'la seule est signalée');
    await tester.tap(find.text('Appliquer').first);
    await settle(tester);
    await tester.tap(find.text('Appliquer').last); // confirmation
    await settle(tester);
    final write = requests.lastWhere((r) => r.startsWith('PUT /api/config/set'));
    expect(jsonDecode(write.split(' ').skip(2).join(' ')), {
      'requires_restart': 0,
      'update_topic': 'config/cameras/porte/objects',
      'config_data': {
        'cameras': {
          'porte': {
            'objects': {
              'filters': {
                'person': {'threshold': 0.83},
              },
            },
          },
        },
      },
    });
    expect(find.textContaining('score jusqu\'à'), findsNothing, reason: 'signalements oubliés une fois corrigés');
    // Caméra avec une zone que ses alertes n'exigent pas.
    expect(find.textContaining('N\'alerter que dans : allee'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Alerte d\'essai : règles réelles, et raison du silence', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final alerts = <Map<Object?, Object?>>[];
    String? blocked;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (call) async {
        if (call.method == 'overlayAllowed') return false;
        if (call.method != 'showAlert') return null;
        alerts.add(call.arguments as Map<Object?, Object?>);
        return blocked;
      },
    );
    await tester.pumpWidget(const MaterialApp(home: RulesScreen()));
    await settle(tester);
    Future<void> simulate() async {
      await tester.tap(find.text('Simuler une alerte'));
      await settle(tester);
      await tester.tap(find.text('Envoyer l\'alerte d\'essai'));
      await settle(tester);
    }

    await simulate();
    expect(find.textContaining('Une vraie alerte de ce type'), findsOneWidget);
    final sent = jsonDecode(alerts.single['json']! as String) as Map<String, dynamic>;
    expect(sent, containsPair('style', 'normal'));
    expect(sent['link'], startsWith('frigate://live/'));
    // Télé sans l'autorisation : l'essai le dit, et mène au réglage.
    blocked = 'overlay';
    await tester.tap(find.text('Envoyer l\'alerte d\'essai'));
    await settle(tester);
    expect(find.textContaining('Une vraie alerte de ce type'), findsNothing);
    await tester.tap(find.text('Corriger'));
    await settle(tester);
    expect(find.text('Autoriser'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    blocked = null;
    await tester.tapAt(const Offset(200, 20)); // ferme la feuille
    await settle(tester);
    await tester.tap(find.byType(Switch).first); // coupe la seule règle
    await settle(tester);
    await simulate();
    expect(find.textContaining('aucune règle active'), findsOneWidget);
    await tester.tapAt(const Offset(200, 20));
    await settle(tester);
    await tester.tap(find.byType(Switch).first);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Mode : nuit automatique, réglée et expliquée', (tester) async {
    tester.view.physicalSize = const Size(412, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => tester.runAsync(() => setNightHours(hours: null)));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (call) async => call.method == 'watching' ? true : null,
    );
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await settle(tester);
    expect(find.textContaining('Seules les règles prévues pour ce mode'), findsOneWidget);
    await tester.tap(find.text('Nuit automatique'));
    await settle(tester);
    expect(find.text('De 22:00'), findsOneWidget);
    expect(await tester.runAsync(nightHours), ('22:00', '07:00'));

    // Heures autour de maintenant : le mode affiché passe à Nuit, et Maison explique pourquoi il y reste.
    String hour(int offset) => '${((DateTime.now().hour + offset) % 24).toString().padLeft(2, '0')}:00';
    await tester.runAsync(() => setNightHours(hours: (hour(-1), hour(2))));
    await tester.pump(const Duration(seconds: 3)); // relecture périodique
    await settle(tester);
    expect(tester.widget<SegmentedButton<int>>(find.byType(SegmentedButton<int>)).selected, {2});
    await tester.tap(find.text('Maison').last);
    await settle(tester);
    expect(find.textContaining('Nuit automatique jusqu\'à ${hour(2)}'), findsOneWidget);
    await tester.tap(find.text('Absent'));
    await settle(tester);
    expect(await tester.runAsync(alertMode), 1, reason: 'absent n\'est pas touché');
    await tester.runAsync(() => setAlertMode(mode: 0));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV : fenêtre d\'alerte réglée à la télécommande', (tester) async {
    tester.view.physicalSize = const Size(960, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => uiPrefs.remove('popup'));
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (call) async {
        calls.add(call.method);
        return call.method == 'overlayAllowed' ? true : null;
      },
    );
    await tester.pumpWidget(const MaterialApp(home: TvPopupScreen()));
    await settle(tester);
    await tester.tap(find.byTooltip('Taille : plus'));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('En bas à gauche'));
    await tester.pump();
    await tester.tap(find.text('cour').first);
    await tester.pump();
    final prefs = jsonDecode(uiPrefs['popup']!) as Map<String, dynamic>;
    expect((prefs['size'], prefs['pos']), (40, 'bl'));
    expect(prefs['cams'], isNot(contains(endsWith('/cour'))));
    expect(prefs['cams'], contains(endsWith('/porte')));
    await tester.tap(find.text('cour').first);
    await tester.pump();
    expect(
      (jsonDecode(uiPrefs['popup']!) as Map)['cams'],
      isNull,
      reason: 'toutes cochées = toutes, futures comprises',
    );
    await tester.tap(find.text('Voir la fenêtre maintenant'));
    await tester.pump();
    expect(calls, contains('previewPopup'));

    // Fenêtre propre aux urgences : ses changements ne touchent pas l'autre.
    await tester.tap(find.text('Une autre fenêtre pour les urgences'));
    await tester.pump();
    await tester.tap(find.byTooltip('Taille : plus'));
    await tester.pump();
    var both = jsonDecode(uiPrefs['popup']!) as Map<String, dynamic>;
    expect((both['size'], both['pos'], both['urgent']['size'], both['urgent']['pos']), (40, 'bl', 65, 'cc'));
    await tester.tap(find.text('Régler les normales'));
    await tester.pump();
    await tester.tap(find.byTooltip('Taille : moins'));
    await tester.pump();
    both = jsonDecode(uiPrefs['popup']!) as Map<String, dynamic>;
    expect((both['size'], both['urgent']['size']), (35, 65));
    await tester.tap(find.text('Une autre fenêtre pour les urgences'));
    await tester.pump();
    expect((jsonDecode(uiPrefs['popup']!) as Map)['urgent'], isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Clip de review en paysage : barre gardée sur tablette, plein écran sur téléphone', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (size, tablet) in [(const Size(1280, 800), true), (const Size(915, 412), false)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(const FrigateApp());
      await settle(tester);
      await tester.tap(find.text('Review').last);
      await settle(tester);
      await tester.tap(find.textContaining('porte · ').first);
      await settle(tester);
      expect(find.byTooltip('Review suivante'), tablet ? findsOneWidget : findsNothing, reason: '$size');
      expect(find.text('Zones : allee'), tablet ? findsOneWidget : findsNothing, reason: 'détails à côté de la vidéo');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Enregistrements : chronologie du mouvement et des alertes, toucher pour se déplacer', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final server = (await tester.runAsync(listServers))!.firstWhere((s) => s.name == 'Maison');
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    double? seeked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ActivityTimeline(
              server: server,
              camera: 'porte',
              from: now - 1800,
              to: now,
              now: now - 900,
              onSeek: (t) => seeked = t,
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.bySemanticsLabel('Chronologie'), findsOneWidget);
    expect(find.textContaining('indisponible'), findsNothing, reason: 'mouvement et reviews lus');
    expect(requests, contains('/api/review/activity/motion'));

    // Toucher aux trois quarts de la frise : trois quarts de la demi-heure.
    final box = tester.getRect(find.byType(CustomPaint).last);
    await tester.tapAt(Offset(box.left + box.width * 0.75, box.center.dy));
    await tester.pump();
    expect(seeked, closeTo(now - 450, 5));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });
}
