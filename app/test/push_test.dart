import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/push.dart';
import 'package:frigate_mobile/servers.dart';
import 'package:frigate_mobile/settings.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/api/push.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';
import 'package:material_ui/material_ui.dart';

class _Core implements RustLibApi {
  final asked = <String>[];
  var states = <PushView>[];

  @override
  dynamic noSuchMethod(Invocation i) {
    final name = i.memberName.toString();
    if (name.contains('PushStates')) return Future.value(states);
    if (name.contains('ListServers')) return Future.value([server(1, 'Maison')]);
    if (name.contains('CheckServer')) {
      return Future.value(const ServerStatus(route: RouteDto.local, version: '0.18.4'));
    }
    if (name.contains('UntrustedFingerprint')) return Future<String?>.value();
    if (name.contains('WatchStatuses')) return <WatchStatusView>[];
    if (name.contains('ListSilences')) return Future.value(<SilenceView>[]);
    if (name.contains('NightHours')) return Future<(String, String)?>.value();
    if (name.contains('AlertMode')) return Future.value(0);
    if (name.contains('PushDiagnose')) {
      states = [push(1, error: 'Frigate n\'a pas redémarré'), ...states.skip(1)];
      return Future<void>.value();
    }
    if (name.contains('RestartFrigate') || name.contains('PushTest')) {
      asked.add(name.contains('PushTest') ? 'essai' : 'redémarrage');
      return Future<void>.value();
    }
    return super.noSuchMethod(i);
  }
}

ServerView server(int id, String name) => ServerView(
  id: id,
  name: name,
  authKind: AuthKindDto.none,
  active: true,
  hasPassword: false,
  headerNames: const [],
  hasClientIdentity: false,
);

PushView push(int id, {bool ok = false, bool registered = true, double last = 0, String? error}) =>
    PushView(serverId: id, ok: ok, registered: registered, last: last, error: error);

void main() {
  final core = _Core();
  setUpAll(() => RustLib.initMock(api: core));
  final calls = <String>[];

  void phone(WidgetTester tester, double height) {
    tester.view.physicalSize = Size(320, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    calls.clear();
    core.asked.clear();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('frigate/platform'), (c) async {
      calls.add(c.method == 'setPref' ? '${c.arguments}' : c.method);
      return const {'watching', 'batteryFree', 'notificationsAllowed', 'pushAvailable'}.contains(c.method)
          ? true
          : null;
    });
  }

  testWidgets('chaque étape dit quoi faire ; l\'essai attend un vrai réveil', (tester) async {
    phone(tester, 2200);
    core.states = [
      push(1),
      push(2, ok: true, last: 1e9),
      push(3, last: 1e9),
      push(4, registered: false, error: 'Les notifications sont désactivées dans Frigate.'),
      push(5, registered: false),
    ];
    await tester.pumpWidget(
      MaterialApp(home: PushScreen(servers: [for (var i = 1; i < 6; i++) server(i, 'Serveur $i')])),
    );
    await tester.pumpAndSettle();
    expect(calls, contains('pushSync'));
    expect(find.textContaining('Redémarrez Frigate'), findsOneWidget);
    expect(find.textContaining('Prêt. Dernier réveil'), findsOneWidget);
    expect(find.textContaining('arrivée sans réveil'), findsOneWidget);
    expect(find.textContaining('désactivées dans Frigate'), findsOneWidget);
    expect(find.text('Inscription en cours…'), findsOneWidget);
    expect(find.text('Réessayer'), findsOneWidget);

    await tester.tap(find.text('Redémarrer Frigate').first);
    await tester.pumpAndSettle();
    expect(core.asked, isEmpty, reason: 'pas avant la confirmation');
    await tester.tap(find.text('Redémarrer'));
    await tester.pumpAndSettle();
    expect(core.asked, ['redémarrage']);

    await tester.tap(find.text('Essayer').first);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Essai…'), findsOneWidget, reason: 'envoyé ne veut pas dire reçu');
    core.states = [push(1, ok: true, last: 2e9), ...core.states.skip(1)];
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Google réveille bien ce téléphone.'), findsOneWidget);

    core.states = [push(1), ...core.states.skip(1)];
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.text('Essayer').first);
    for (var i = 0; i < 21; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text('Frigate n\'a pas redémarré'), findsOneWidget, reason: 'cause de l\'échec');

    await tester.pump(const Duration(seconds: 45));
    await tester.pump();
    expect(find.textContaining('Pas de réponse'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('choisir Google inscrit le téléphone, en changer l\'oublie', (tester) async {
    phone(tester, 2600);
    addTearDown(() => uiPrefs.remove('pollMinutes'));
    core.states = [push(1, registered: false)];
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alertes en veille'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Immédiates par Google : économe'));
    await tester.pumpAndSettle();
    expect(calls.indexOf('{key: pollMinutes, value: google}'), lessThan(calls.indexOf('pushSync')));
    expect(find.byType(PushScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Alertes en veille'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chaque minute'));
    await tester.pumpAndSettle();
    expect(calls, contains('pushForget'));
    expect(find.text('Alertes par Google'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
