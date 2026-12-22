import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/settings.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';
import 'package:material_ui/material_ui.dart';

/// Faux core, hors de chez soi : Pangolin demande une connexion jusqu'à `signedIn`.
class _Core implements RustLibApi {
  bool saved = false, signedIn = false;
  String? localUrl, unknownCertificate;

  @override
  dynamic noSuchMethod(Invocation i) {
    final name = i.memberName.toString();
    if (name.contains('ListServers')) return _list();
    if (name.contains('SaveServer')) return _save();
    if (name.contains('CheckServer')) return _check();
    if (name.contains('UntrustedFingerprint')) return Future.value(unknownCertificate);
    if (name.contains('WatchStatuses')) return <WatchStatusView>[];
    if (name.contains('ListSilences')) return Future.value(<SilenceView>[]);
    if (name.contains('NightHours')) return Future<(String, String)?>.value();
    if (name.contains('AlertMode')) return Future.value(0);
    return super.noSuchMethod(i);
  }

  Future<int> _save() async {
    saved = true;
    return 7;
  }

  Future<ServerStatus> _check() async => signedIn
      ? const ServerStatus(route: RouteDto.remote, version: '0.18.4')
      : throw const CoreError(kind: CoreErrorKind.authRequired, message: '');

  Future<List<ServerView>> _list() async => [
    if (saved)
      ServerView(
        id: 7,
        name: 'Maison',
        localUrl: localUrl,
        remoteUrl: 'https://frigate.exemple.fr',
        authKind: AuthKindDto.none,
        active: true,
        hasPassword: false,
        headerNames: List.of([]), // objet neuf à chaque lecture, comme le vrai core
        hasClientIdentity: false,
      ),
  ];
}

class _Current implements RustLibApi {
  _Current(this.core);
  final _Core Function() core;
  @override
  dynamic noSuchMethod(Invocation i) => core().noSuchMethod(i);
}

void main() {
  var core = _Core();
  // Le core ne se remplace qu'une fois par fichier : il renvoie à celui du test en cours.
  setUpAll(() => RustLib.initMock(api: _Current(() => core)));

  testWidgets('nouveau serveur derrière Pangolin : la connexion s\'ouvre, puis l\'ancienne erreur disparaît', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (_) async => null,
    );
    core = _Core();
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    Future<void> save() async {
      await tester.tap(find.text('Enregistrer et tester'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // Pas de WebView dans les tests : l'écran Pangolin s'ouvre mais ne peut pas s'afficher.
      expect('${tester.takeException()}', contains('WebViewPlatform'), reason: 'page Pangolin ouverte toute seule');
    }

    await tester.tap(find.text('Ajouter un serveur'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Nom'), 'Maison');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'URL distante (facultatif)'),
      'https://frigate.exemple.fr',
    );
    await tester.tap(find.text('Aucune'));
    await tester.pumpAndSettle();
    await save();

    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    nav.pop(false); // abandon : on reste sur le formulaire
    await tester.pumpAndSettle();
    expect(find.text('Connexion SSO requise (Pangolin).'), findsOneWidget);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('Connexion SSO requise (Pangolin).'), findsWidgets, reason: 'ligne du serveur en erreur');

    expect(find.text('Se connecter'), findsOneWidget, reason: 'la ligne propose la connexion');
    expect(find.textContaining('certificat local'), findsNothing);

    await tester.tap(find.text('Maison').first);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5)); // le message s'efface et libère le bouton
    await tester.pumpAndSettle();
    await save();
    core.signedIn = true;
    nav.pop(true);
    await tester.pumpAndSettle();
    expect(find.text('Connecté à Frigate 0.18.4'), findsOneWidget);
    expect(find.text('Frigate 0.18.4 · accès distant'), findsOneWidget);
    expect(find.text('Connexion SSO requise (Pangolin).'), findsNothing, reason: 'ancienne erreur');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rentré chez soi : certificat local signalé ; notifications coupées dans Android : signalées', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var allowed = false;
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('frigate/platform'), (c) async {
      calls.add(c.method);
      return switch (c.method) {
        'watching' => false,
        'batteryFree' => true,
        'notificationsAllowed' => allowed,
        'setWatching' => allowed,
        _ => null,
      };
    });
    core = _Core()
      ..saved = true
      ..localUrl = 'https://192.0.2.10:8971'
      ..unknownCertificate = 'ab' * 32;
    core.signedIn = true;
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Frigate 0.18.4 · accès distant'), findsOneWidget);
    expect(find.textContaining('accepter le certificat local'), findsOneWidget);
    expect(find.text('Bloquées par Android'), findsNothing, reason: 'notifications non demandées');

    await tester.tap(find.widgetWithText(SwitchListTile, 'Notifications'));
    await tester.pumpAndSettle();
    expect(find.text('Bloquées par Android'), findsOneWidget);
    await tester.tap(find.text('Autoriser'));
    await tester.pump();
    expect(calls, contains('openNotificationSettings'));

    calls.clear();
    allowed = true; // autorisées dans les réglages Android
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(calls, contains('setWatching'), reason: 'activation terminée sans retoucher l\'interrupteur');
    expect(find.text('Bloquées par Android'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
