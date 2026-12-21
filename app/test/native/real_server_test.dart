// Contre un vrai Frigate (serveur de démo) : toutes les lectures et écritures du cœur, à travers le pont.
// Ignoré sans FRIGATE_DEMO. Serveur : tools/frigate-demo/start.sh, qui affiche les variables à exporter, puis
//   flutter test test/native/real_server_test.dart
// FRIGATE_DEMO_DIR contient admin.pw et viewer.pw (compte « lecteur »). Offre WebRTC : celle d'un vrai client (aiortc).
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/live.dart' show sdpHasAudio;
import 'package:frigate_mobile/servers.dart' show describeError;
import 'package:frigate_mobile/src/rust/api/admin.dart';
import 'package:frigate_mobile/src/rust/api/alerts.dart';
import 'package:frigate_mobile/src/rust/api/browse.dart';
import 'package:frigate_mobile/src/rust/api/control.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/api/library.dart';
import 'package:frigate_mobile/src/rust/api/motion.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';

final _url = Platform.environment['FRIGATE_DEMO'];
final _dir = Platform.environment['FRIGATE_DEMO_DIR'] ?? '.';
String _secret(String name) => File('$_dir/$name').readAsStringSync().trim();

/// Corps d'une URL (proxy local du cœur) : statut et premiers octets.
Future<(int, List<int>)> _get(String url, {int max = 64 * 1024}) async {
  final client = HttpClient();
  try {
    final res = await (await client.getUrl(Uri.parse(url))).close();
    final body = <int>[];
    await for (final chunk in res) {
      body.addAll(chunk);
      if (body.length >= max) break;
    }
    return (res.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

bool _has(List<int> body, String ascii) => latin1.decode(body, allowInvalid: true).contains(ascii);

void main() {
  late int admin;
  late int viewer;
  final now = DateTime.now().millisecondsSinceEpoch / 1000;

  setUpAll(() async {
    if (_url == null) return;
    final dir = await Directory.systemTemp.createTemp('frigate-demo');
    await RustLib.init(
      externalLibrary: ExternalLibrary.open(File('../target/debug/librust_lib_frigate_mobile.so').absolute.path),
    );
    await initCore(dbPath: '${dir.path}/t.db', dataKey: List.filled(32, 7));
    final pin = await tlsFingerprint(url: _url!);
    Future<int> add(String name, String user, String file) => saveServer(
      input: ServerInput(
        id: 0,
        name: name,
        localUrl: _url,
        localTlsPin: pin,
        authKind: AuthKindDto.frigate,
        username: user,
        password: _secret(file),
        remoteHeaders: const [],
      ),
    );
    admin = (await add('Démo admin', 'admin', 'admin.pw')).toInt();
    viewer = (await add('Démo lecteur', 'lecteur', 'viewer.pw')).toInt();
  });

  final skip = _url == null ? 'FRIGATE_DEMO absent' : null;

  test('Connexion, mauvais mot de passe, certificat épinglé', () async {
    final s = await checkServer(id: admin);
    expect(s.version, startsWith('0.'));
    final bad = await saveServer(
      input: ServerInput(
        id: 0,
        name: 'Faux',
        localUrl: _url,
        localTlsPin: await tlsFingerprint(url: _url!),
        authKind: AuthKindDto.frigate,
        username: 'admin',
        password: 'pas-le-bon',
        remoteHeaders: const [],
      ),
    );
    await expectLater(
      checkServer(id: bad),
      throwsA(isA<CoreError>().having((e) => e.kind, 'kind', CoreErrorKind.badCredentials)),
    );
    // Empreinte fausse : refus, pas de connexion silencieuse.
    final pinned = await saveServer(
      input: ServerInput(
        id: 0,
        name: 'Épinglé faux',
        localUrl: _url,
        localTlsPin: 'AA' * 32,
        authKind: AuthKindDto.frigate,
        username: 'admin',
        password: _secret('admin.pw'),
        remoteHeaders: const [],
      ),
    );
    await expectLater(checkServer(id: pinned), throwsA(anything));
    await deleteServer(id: bad);
    await deleteServer(id: pinned);
  }, skip: skip);

  test('Caméras, groupes, santé, statistiques, stockage', () async {
    final cams = await listCameras(serverId: admin);
    expect(cams.map((c) => c.name), containsAll(['entree', 'rue', 'jardin']));
    expect(cams.firstWhere((c) => c.name == 'entree').zones, contains('allee'));
    final groups = await cameraGroups(serverId: admin);
    expect(groups.firstWhere((g) => g.name == 'exterieur').cameras, containsAll(['rue', 'jardin']));
    final h = await serverHealth(serverId: admin);
    expect(h.cameras.where((c) => c.online).length, 3, reason: 'les trois caméras envoient des images');
    expect(h.detectors, isNotEmpty);
    final history = await statsHistory(serverId: admin);
    expect(history, isNotNull);
    await cameraStorage(serverId: admin);
    await unreviewedAlerts(serverId: admin);
    final active = await activeObjects(serverId: admin);
    expect(active, isA<List<CameraActivity>>());
  }, skip: skip);

  test('Reviews, objets suivis, parcours, recherche, enregistrements, mouvement', () async {
    final alerts = await listReviews(serverId: admin, severity: SeverityDto.alert, unreviewed: false, limit: 50);
    expect(alerts, isNotEmpty, reason: 'des personnes passent devant entree et jardin');
    final r = await getReview(serverId: admin, reviewId: alerts.first.id);
    expect(r.camera, alerts.first.camera);
    final evs = await reviewEvents(serverId: admin, ids: r.detections);
    expect(evs, isNotEmpty);
    final events = await listEvents(serverId: admin, limit: 50);
    expect(events.map((e) => e.label), contains('person'));
    final done = events.firstWhere((e) => e.endTime != null, orElse: () => events.first);
    final steps = await eventTimeline(serverId: admin, eventId: done.id);
    expect(steps, isNotEmpty, reason: 'parcours de l\'objet');
    expect(
      (await listEvents(serverId: admin, camera: 'entree', zone: 'allee', limit: 5)).every((e) => e.camera == 'entree'),
      isTrue,
    );
    // Recherche sémantique non activée sur la démo : message clair attendu, pas un plantage.
    try {
      await searchEvents(serverId: admin, query: 'personne', limit: 5);
    } on CoreError catch (e) {
      expect(describeError(e), isNotEmpty);
    }
    final days = await recordingDays(serverId: admin, camera: 'entree', timezone: 'Europe/Paris');
    expect(days, isNotEmpty, reason: 'enregistrement activé');
    final motion = await motionActivity(serverId: admin, after: now - 1800, before: now, scale: 30);
    expect(motion, isNotEmpty);
    final act = await cameraActivity(serverId: admin, camera: 'entree');
    expect(act, isNotNull);
  }, skip: skip);

  test('Médias par le proxy local : image, capture, clip HLS, direct MP4', () async {
    final (status, jpg) = await _get(snapshotUrl(serverId: admin, camera: 'entree', height: 360));
    expect(status, 200);
    expect(
      _has(jpg.take(16).toList(), 'WEBP') || (jpg[0] == 0xFF && jpg[1] == 0xD8),
      isTrue,
      reason: 'image WebP ou JPEG',
    );
    final latest = await _get(mediaFileUrl(serverId: admin, kind: 'latest', id: 'entree'));
    expect(latest.$1, 200);
    final ev = (await listEvents(serverId: admin, limit: 20)).firstWhere((e) => e.hasSnapshot);
    expect((await _get(ev.imageUrl)).$1, 200, reason: 'miniature de l\'objet suivi');
    final debug = await _get(
      debugFrameUrl(serverId: admin, camera: 'entree', layers: ['bbox', 'zones'], height: 360, tick: 1),
    );
    expect(debug.$1, 200);
    final frame = await _get(recordingFrameUrl(serverId: admin, camera: 'entree', time: now - 120, height: 360));
    expect(frame.$1, 200, reason: 'image d\'un enregistrement');
    final hls = await _get(reviewClipUrl(serverId: admin, camera: 'entree', startTime: now - 120, endTime: now - 60));
    expect(hls.$1, 200);
    expect(_has(hls.$2, '#EXTM3U'), isTrue);
    // Direct MP4 (pont MSE → MP4 fragmenté) : l'en-tête ftyp arrive.
    final mp4 = await _get(
      liveMp4Url(serverId: admin, stream: 'entree'),
      max: 4096,
    ).timeout(const Duration(seconds: 20));
    expect(mp4.$1, 200);
    expect(_has(mp4.$2, 'ftyp'), isTrue);
  }, skip: skip);

  test('WebRTC : réponse de go2rtc à une offre de vrai client', () async {
    final String answer;
    try {
      answer = await webrtcAnswer(
        serverId: admin,
        stream: 'entree',
        offerSdp: File('../tools/frigate-demo/offer.sdp').readAsStringSync(),
      );
    } on CoreError catch (e) {
      fail('WebRTC : ${e.kind} ${e.message}');
    }
    expect(answer, contains('m=video'));
    // Caméra en AAC : go2rtc n'envoie pas l'audio en WebRTC, l'app bascule sur le MP4 pour le son.
    expect(sdpHasAudio(answer), isFalse);
  }, skip: skip);

  test(
    'Écritures admin : vu, bascule, événement manuel, export, groupe, description',
    () async {
      final alerts = await listReviews(serverId: admin, severity: SeverityDto.alert, unreviewed: false, limit: 5);
      final id = alerts.first.id;
      await setReviewed(serverId: admin, ids: [id], reviewed: true);
      expect((await getReview(serverId: admin, reviewId: id)).reviewed, isTrue);
      await setReviewed(serverId: admin, ids: [id], reviewed: false);
      expect((await getReview(serverId: admin, reviewId: id)).reviewed, isFalse);

      // Bascule par le WebSocket, relue dans l'état de la caméra.
      Future<bool> snapshots() async =>
          (await cameraSwitches(serverId: admin, camera: 'rue')).firstWhere((s) => s.command == 'snapshots').enabled;
      await setSwitch(serverId: admin, camera: 'rue', command: 'snapshots', enabled: false);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await snapshots(), isFalse);
      await setSwitch(serverId: admin, camera: 'rue', command: 'snapshots', enabled: true);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await snapshots(), isTrue);

      final manual = await startManualEvent(serverId: admin, camera: 'rue', maxSeconds: 60);
      expect(manual, isNotEmpty);
      await Future<void>.delayed(const Duration(seconds: 3));
      await endManualEvent(serverId: admin, eventId: manual);

      final before = (await listExports(serverId: admin)).length;
      await createExport(serverId: admin, camera: 'entree', start: now - 90, end: now - 30, name: 'Essai VIGYNOX');
      List<ExportView> exports = [];
      for (var i = 0; i < 30 && exports.length <= before; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        exports = await listExports(serverId: admin);
      }
      final export = exports.firstWhere((e) => e.name == 'Essai VIGYNOX');
      await renameExport(serverId: admin, id: export.id, name: 'Essai renommé');
      expect((await listExports(serverId: admin)).any((e) => e.name == 'Essai renommé'), isTrue);
      final caseId = await createExportCase(serverId: admin, name: 'Dossier essai', description: '');
      await moveExports(serverId: admin, ids: [export.id], caseId: caseId);
      expect((await listExports(serverId: admin)).firstWhere((e) => e.id == export.id).caseId, caseId);
      await deleteExportCase(serverId: admin, id: caseId, deleteExports: false);
      await deleteExports(serverId: admin, ids: [export.id]);
      expect((await listExports(serverId: admin)).any((e) => e.id == export.id), isFalse);

      await saveCameraGroup(
        serverId: admin,
        oldName: null,
        name: 'essai',
        cameras: ['entree'],
        icon: 'LuHouse',
        order: PlatformInt64Util.from(5),
      );
      expect((await cameraGroups(serverId: admin)).any((g) => g.name == 'essai'), isTrue);
      await deleteCameraGroup(serverId: admin, name: 'essai');
      expect((await cameraGroups(serverId: admin)).any((g) => g.name == 'essai'), isFalse);

      final ev = (await listEvents(serverId: admin, limit: 5)).first;
      await setSubLabel(serverId: admin, eventId: ev.id, subLabel: 'Facteur');
      await setDescription(serverId: admin, eventId: ev.id, description: 'Passe devant la porte');
      // Objet encore suivi : Frigate écrit sous-libellé et description en base un peu plus tard.
      EventView? again;
      for (var n = 0; n < 15 && (again?.subLabel != 'Facteur' || again?.description == null); n++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        again = (await listEvents(serverId: admin, limit: 50)).firstWhere((e) => e.id == ev.id);
      }
      expect(again!.subLabel, 'Facteur');
      expect(again.description, 'Passe devant la porte');
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'Administration : configuration, journaux, visages, classification, chat',
    () async {
      final yaml = await configRaw(serverId: admin);
      expect(yaml, contains('cameras:'));
      for (final service in ['frigate', 'go2rtc', 'nginx']) {
        final logs = await serviceLogs(serverId: admin, service: service, lines: 50);
        expect(logs.lines, isNotEmpty, reason: service);
      }
      final faces = await faceLibrary(serverId: admin);
      expect(faces, isNotNull);
      expect(await classificationModels(serverId: admin), isEmpty);
      // IA générative non configurée : message de Frigate, pas un plantage.
      try {
        await chat(serverId: admin, chain: '', text: 'Bonjour', decisions: const []);
      } on CoreError catch (e) {
        expect(describeError(e), isNotEmpty);
      }
      // Recherche de mouvement dans une zone (tâche de fond de Frigate), puis abandon.
      final job = await startMotionSearch(
        serverId: admin,
        camera: 'entree',
        start: now - 300,
        end: now - 60,
        polygon: [0, 0.5, 1, 0.5, 1, 1, 0, 1],
        minArea: 0.01,
      );
      await motionSearchStatus(serverId: admin, camera: 'entree', jobId: job);
      await cancelMotionSearch(serverId: admin, camera: 'entree', jobId: job);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('Compte viewer : lectures permises, écritures refusées avec un message clair', () async {
    expect(await listCameras(serverId: viewer), isNotEmpty);
    expect(await listReviews(serverId: viewer, severity: SeverityDto.alert, unreviewed: false, limit: 5), isNotEmpty);
    for (final write in <Future<void> Function()>[
      () => saveCameraGroup(
        serverId: viewer,
        oldName: null,
        name: 'refus',
        cameras: ['entree'],
        icon: 'LuHouse',
        order: PlatformInt64Util.from(9),
      ),
      () => configRaw(serverId: viewer),
    ]) {
      try {
        await write();
        fail('écriture acceptée pour un viewer');
      } on CoreError catch (e) {
        expect(describeError(e), isNotEmpty);
        // ignore: avoid_print
        print('viewer refusé : ${describeError(e)}');
      }
    }
  }, skip: skip);

  test(
    'Fausses alertes : signaler, puis seuil, masque et zones écrits dans Frigate et appliqués à chaud',
    () async {
      final before = await configRaw(serverId: admin);
      try {
        final review = (await listReviews(
          serverId: admin,
          severity: SeverityDto.alert,
          unreviewed: false,
          limit: 50,
        )).firstWhere((r) => r.camera == 'entree');
        Future<AdviceView> advice() async {
          await markFalseAlarm(serverId: admin, reviewId: review.id);
          return (await falseAlarmAdvice(serverId: admin)).items
              .firstWhere((a) => a.camera == 'entree' && a.label == 'person');
        }

        final first = await advice();
        // ignore: avoid_print
        print(
          'conseil : seuil ${first.currentThreshold} → ${first.threshold}, ${first.realCount} vraies, faux max ${first.falseMax}',
        );
        expect(first.falseCount, greaterThan(0));
        await setObjectThreshold(serverId: admin, camera: 'entree', label: 'person', threshold: 0.76);
        expect((await advice()).currentThreshold, closeTo(0.76, 1e-9), reason: 'appliqué sans redémarrage');

        await addObjectMask(
          serverId: admin,
          camera: 'entree',
          label: 'person',
          spot: Float64List.fromList([0.1, 0.1, 0.2, 0.3]),
        );
        expect(
          await configRaw(serverId: admin),
          allOf(contains('vigynox_'), contains('0.1,0.1,0.2,0.1,0.2,0.3,0.1,0.3')),
        );
        expect((await advice()).currentThreshold, closeTo(0.76, 1e-9), reason: 'le masque garde le seuil');

        await setAlertZones(serverId: admin, camera: 'entree', zones: ['allee']);
        final after = await falseAlarmAdvice(serverId: admin);
        expect(after.zoneless.map((z) => z.camera), isNot(contains('entree')));
        await expectLater(
          setObjectThreshold(serverId: viewer, camera: 'entree', label: 'person', threshold: 0.8),
          throwsA(isA<CoreError>()),
        );
        final sim = await simulateAlert(serverId: admin, camera: 'entree', label: 'person');
        expect(jsonDecode(sim.json)['camera'], 'entree');
        expect(sim.image, isNotNull);
      } finally {
        await saveConfig(serverId: admin, yaml: before, restart: false);
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
