// Test du pont Dart ↔ Rust contre la bibliothèque compilée pour la machine de dev.
// Lancer : cargo build -p rust_lib_frigate_mobile && flutter test test/native
@TestOn('linux')
library;

import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/rules.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';

void main() {
  final lib = File('../target/debug/librust_lib_frigate_mobile.so');
  if (!lib.existsSync()) {
    test('pont Rust', () {}, skip: 'compiler d\'abord : cargo build -p rust_lib_frigate_mobile');
    return;
  }

  setUpAll(() async {
    await RustLib.init(externalLibrary: ExternalLibrary.open(lib.absolute.path));
    final dir = await Directory.systemTemp.createTemp('frigate');
    await initCore(dbPath: '${dir.path}/t.db', dataKey: List.filled(32, 7));
  });

  test('serveur : création, secrets conservés, en-têtes affichés par nom', () async {
    const base = ServerInput(
      id: 0,
      name: 'Maison',
      localUrl: 'https://192.168.1.10:8971',
      remoteUrl: 'https://frigate.exemple.fr',
      authKind: AuthKindDto.frigate,
      username: 'admin',
      password: 'secret',
      remoteHeaders: [HeaderEntry(name: 'P-Access-Token', value: 'jeton')],
    );
    final id = await saveServer(input: base);
    var s = (await listServers()).single;
    expect(s.id, id);
    expect(s.active, isTrue);
    expect(s.hasPassword, isTrue);
    expect(s.headerNames, ['P-Access-Token']);

    // Changement de nom seul : mot de passe et jeton gardés.
    await saveServer(
      input: ServerInput(
        id: id,
        name: 'Maison 2',
        localUrl: base.localUrl,
        remoteUrl: base.remoteUrl,
        authKind: base.authKind,
        username: 'admin',
        remoteHeaders: const [HeaderEntry(name: 'P-Access-Token')],
      ),
    );
    s = (await listServers()).single;
    expect(s.name, 'Maison 2');
    expect(s.hasPassword, isTrue);
    expect(s.headerNames, ['P-Access-Token']);

    // Port 5000 refusé côté core aussi (http).
    await expectLater(
      saveServer(
        input: ServerInput(
          id: id,
          name: 'x',
          localUrl: 'http://192.168.1.10:5000',
          authKind: AuthKindDto.none,
          remoteHeaders: const [],
        ),
      ),
      throwsA(isA<CoreError>().having((e) => e.kind, 'kind', CoreErrorKind.invalid)),
    );

    final st = watchStatuses();
    expect(st.single.serverId, id);
    expect(st.single.state, WatchStateDto.stopped);
  });

  test('règles : défaut, ajout, validation, suppression', () async {
    final initial = await listRules();
    expect(initial, hasLength(1), reason: 'règle par défaut');
    final id = await saveRule(
      rule: const RuleDto(
        id: 0,
        labels: ['person'],
        severity: RuleSeverityDto.any,
        minScore: 0.5,
        quietFrom: '22:00',
        quietTo: '07:00',
        daysMask: 31,
        enabled: true,
        style: RuleStyleDto.urgent,
        image: RuleImageDto.zoom,
        cooldownMin: 5,
        confirmSecs: 10,
        skipKnown: true,
        modes: 6,
      ),
    );
    final saved = (await listRules()).firstWhere((r) => r.id == id);
    expect(saved.labels, ['person']);
    expect(saved.severity, RuleSeverityDto.any);
    expect(saved.style, RuleStyleDto.urgent);
    expect(
      (saved.image, saved.cooldownMin, saved.confirmSecs, saved.skipKnown, saved.modes),
      (RuleImageDto.zoom, 5, 10, true, 6),
    );
    await expectLater(
      saveRule(
        rule: const RuleDto(
          id: 0,
          severity: RuleSeverityDto.alert,
          minScore: 0,
          daysMask: 0,
          enabled: true,
          style: RuleStyleDto.normal,
          image: RuleImageDto.scene,
          cooldownMin: 0,
          confirmSecs: 0,
          skipKnown: false,
          modes: 7,
        ),
      ),
      throwsA(isA<CoreError>()),
    );
    await deleteRule(id: id);
    expect(await listRules(), hasLength(1));
  });

  test('lien de notification : id de review refusé', () async {
    await expectLater(getReview(serverId: 1, reviewId: '../config'), throwsA(isA<CoreError>()));
  });

  // Résumé affiché dans Serveurs : objets nommés en français par le cœur.
  test('résumé d\'une règle', () {
    const all = RuleDto(
      id: 1,
      severity: RuleSeverityDto.alert,
      minScore: 0,
      daysMask: 127,
      enabled: true,
      style: RuleStyleDto.normal,
      image: RuleImageDto.scene,
      cooldownMin: 0,
      confirmSecs: 0,
      skipKnown: false,
      modes: 7,
    );
    expect(ruleSummary(all, {}), 'Alertes · tous les serveurs · toutes les caméras · tous les jours');
    final r = RuleDto(
      id: 2,
      serverId: 1,
      camera: 'portail',
      labels: ['person'],
      zones: ['allee'],
      severity: RuleSeverityDto.any,
      minScore: 0.7,
      quietFrom: '22:00',
      quietTo: '07:00',
      daysMask: 0x1F,
      enabled: true,
      style: RuleStyleDto.urgent,
      image: RuleImageDto.hidden,
      cooldownMin: 5,
      confirmSecs: 10,
      skipKnown: true,
      modes: 6,
    );
    expect(
      ruleSummary(r, {1: 'Maison'}),
      'Alertes et détections · Maison · portail · personne · zones allee · score ≥ 70 % · présence ≥ 10 s · inconnus seulement · au plus toutes les 5 min · lun–ven · silence 22:00–07:00 · mode Absent et Nuit',
    );
  });
}
