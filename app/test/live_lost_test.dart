import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/live.dart';
import 'package:frigate_mobile/live_panel.dart';
import 'package:frigate_mobile/live_tv.dart';
import 'package:frigate_mobile/player.dart';
import 'package:frigate_mobile/review.dart';
import 'package:frigate_mobile/src/rust/api/browse.dart';
import 'package:frigate_mobile/src/rust/api/control.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';
import 'package:frigate_mobile/tv.dart';
import 'package:material_ui/material_ui.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Faux core : pas de WebRTC, un flux MP4, et un serveur dont la session peut expirer.
class _Core implements RustLibApi {
  bool expired = false;
  int calls = 0;
  final clips = <double>[]; // début de chaque enregistrement ouvert

  @override
  dynamic noSuchMethod(Invocation i) {
    calls++;
    final name = i.memberName.toString();
    if (name.contains('LiveMp4Url')) return 'http://127.0.0.1/live.mp4';
    if (name.contains('SnapshotUrl')) return 'http://127.0.0.1/x.webp';
    if (name.contains('MediaFileUrl')) return 'http://127.0.0.1/x.mp4';
    if (name.contains('ReviewClipUrl')) {
      clips.add(i.namedArguments[#startTime] as double);
      return 'http://127.0.0.1/clip.m3u8';
    }
    if (name.contains('WebrtcAnswer')) return Future.value('v=0\r\n');
    if (name.contains('ReviewEvents')) return Future.value(<EventView>[]);
    if (name.contains('ActiveObjects')) return Future.value(<CameraActivity>[]);
    if (name.contains('CheckServer')) {
      return expired
          ? Future<ServerStatus>.error(const CoreError(kind: CoreErrorKind.authRequired, message: ''))
          : Future.value(const ServerStatus(route: RouteDto.remote, version: '0.18.4'));
    }
    return Future<Never>.error(const CoreError(kind: CoreErrorKind.offline, message: ''));
  }
}

/// Lecteur vidéo dont le test commande les coupures.
class _Player extends VideoPlayerPlatform {
  final streams = <StreamController<VideoEvent>>[];
  bool broken = false, frozen = false;
  bool playing = false;
  int get open => streams.where((s) => s.hasListener).length;
  int _position = 0;

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async => _new();
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => _new();
  int _new() {
    // Sans onCancel, la fermeture du lecteur n'aboutit jamais dans l'horloge des tests.
    streams.add(StreamController<VideoEvent>(onCancel: () async {}));
    if (broken) {
      streams.last.addError(PlatformException(code: 'VideoError', message: 'Source error'));
    } else {
      streams.last.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(days: -1), // direct : durée inconnue, donnée négative par ExoPlayer
          size: const Size(1280, 720),
        ),
      );
    }
    return streams.length - 1;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => streams[playerId].stream;
  @override
  Widget buildView(int playerId) => const SizedBox();
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
  @override
  Future<Duration> getPosition(int playerId) async => Duration(milliseconds: frozen ? _position : ++_position);
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(int playerId, bool preventsDisplaySleep) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<void> play(int playerId) async => playing = true;
  @override
  Future<void> pause(int playerId) async => playing = false;
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
}

final _server = ServerView(
  id: 1,
  name: 'Maison',
  remoteUrl: 'https://frigate.exemple.fr',
  authKind: AuthKindDto.none,
  active: true,
  hasPassword: false,
  headerNames: List.of([]),
  hasClientIdentity: false,
);

void main() {
  final core = _Core();
  setUpAll(() => RustLib.initMock(api: core));
  testWidgets('direct coupé : signalé puis relancé, et la session expirée se renouvelle', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('frigate/platform'),
      (_) async => null,
    );
    // Pas de WebRTC : l'app doit passer d'elle-même au flux MP4.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('FlutterWebRTC.Method'),
      (_) async => throw PlatformException(code: 'indisponible'),
    );
    final player = VideoPlayerPlatform.instance = _Player();
    await tester.pumpWidget(
      MaterialApp(
        home: LivePlayerScreen(
          server: _server,
          camera: const CameraView(name: 'rue', label: 'Rue', stream: 'rue', labels: [], zones: [], streams: []),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    expect(find.text('Direct · MP4'), findsOneWidget);

    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 10));
      await settle();
      expect(find.text('Direct · MP4'), findsOneWidget, reason: 'un direct qui marche n\'est pas coupé');
    }
    expect(player.streams, hasLength(1), reason: 'une seule connexion');

    player.frozen = true;
    await tester.pump(const Duration(seconds: 10));
    await settle();
    await tester.pump(const Duration(seconds: 9)); // moins d'un battement : la relance n'est pas encore partie
    expect(find.text('Direct · MP4'), findsNothing, reason: 'plus de « Direct » sur une image figée');
    expect(find.text('Direct interrompu. Reconnexion…'), findsOneWidget);
    player.frozen = false;
    await tester.pump(const Duration(seconds: 10));
    await settle();
    expect(find.text('Direct · MP4'), findsOneWidget, reason: 'relancé tout seul');

    // Écran éteint : le service garde l'app en vie, mais plus rien ne doit passer par le réseau.
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await settle();
    expect(player.open, 0, reason: 'vidéo fermée');
    final calls = core.calls;
    await tester.pump(const Duration(minutes: 3));
    expect((core.calls, player.open), (calls, 0), reason: 'aucune requête en arrière-plan');
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await settle();
    expect(find.text('Direct · MP4'), findsOneWidget, reason: 'repris au retour');
    expect(player.open, 1);

    core.expired = player.broken = true;
    player.streams.last.addError(PlatformException(code: 'VideoError', message: 'Source error'));
    await settle();
    await tester.pump(const Duration(seconds: 10));
    await settle();
    expect(find.text('Connexion SSO requise (Pangolin).'), findsOneWidget);
    expect(find.text('Se connecter'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('WebRTC connecté mais aucune image décodée : passe en MP4, et s\'en souvient', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('frigate/platform'), (_) async => null);
    var frames = 0, offers = 0;
    const params = {
      'transactionId': '',
      'rtcp': {'cname': '', 'reducedSize': false},
      'headerExtensions': [],
      'encodings': [],
      'codecs': [],
    };
    messenger.setMockMethodCallHandler(const MethodChannel('FlutterWebRTC.Method'), (c) async {
      switch (c.method) {
        case 'createVideoRenderer':
          return {'textureId': 7};
        case 'createPeerConnection':
          return {'peerConnectionId': 'pc'};
        case 'addTransceiver':
          return {
            'transceiverId': 't',
            'direction': 'recvonly',
            'mid': '',
            'sender': {'senderId': 's', 'track': {}, 'rtpParameters': params, 'ownsTrack': false},
            'receiver': {'receiverId': 'r', 'track': {}, 'rtpParameters': params},
          };
        case 'createOffer' || 'getLocalDescription':
          return {'sdp': 'v=0', 'type': 'offer'};
        case 'setRemoteDescription':
          offers++;
          void send(String event, String state) => messenger.handlePlatformMessage(
            'FlutterWebRTC/peerConnectionEventpc',
            const StandardMethodCodec().encodeSuccessEnvelope({'event': event, 'state': state}),
            (_) {},
          );
          send('peerConnectionState', 'connected');
        case 'getStats':
          return {
            'stats': [
              {
                'id': 'v',
                'type': 'inbound-rtp',
                'timestamp': 0.0,
                'values': {'kind': 'video', 'bytesReceived': 90000, 'framesDecoded': frames},
              },
            ],
          };
      }
      return null;
    });
    for (final c in ['FlutterWebRTC/peerConnectionEventpc', 'FlutterWebRTC/Texture7']) {
      messenger.setMockStreamHandler(EventChannel(c), MockStreamHandler.inline(onListen: (_, _) {}));
    }
    core.expired = false;
    VideoPlayerPlatform.instance = _Player();
    Future<void> open(String stream) async {
      await tester.pumpWidget(
        MaterialApp(
          home: LivePlayerScreen(
            key: UniqueKey(),
            server: _server,
            camera: CameraView(name: 'rue', label: 'Rue', stream: stream, labels: [], zones: [], streams: []),
          ),
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await open('large');
    expect(find.text('Direct · MP4'), findsOneWidget, reason: 'un écran noir n\'est pas un direct');
    expect(offers, 1);
    await open('large');
    expect(find.text('Direct · MP4'), findsOneWidget);
    expect(offers, 1, reason: 'le flux qui ne se décode pas n\'est pas retenté');

    frames = 12;
    await open('normal');
    expect(find.text('Direct'), findsOneWidget, reason: 'WebRTC gardé dès qu\'une image arrive');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('téléphone à l\'horizontale : la vidéo seule, commandes au toucher', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('frigate/platform'), (_) async => null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('FlutterWebRTC.Method'),
      (_) async => throw PlatformException(code: 'indisponible'),
    );
    final system = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'SystemChrome.setEnabledSystemUIMode') system.add(c.arguments as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    core.expired = false;
    VideoPlayerPlatform.instance = _Player();
    await tester.pumpWidget(
      MaterialApp(
        home: LivePlayerScreen(
          server: _server,
          camera: const CameraView(name: 'rue', label: 'Rue', stream: 'rue', labels: [], zones: [], streams: []),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    expect(find.byType(LiveActivityPanel), findsOneWidget);
    expect(tester.getTopLeft(find.byType(ZoomView)).dy, kToolbarHeight, reason: 'vidéo collée à la barre');

    tester.view.physicalSize = const Size(915, 412);
    await settle();
    expect(find.byType(LiveActivityPanel), findsNothing, reason: 'pas de frise à côté de la vidéo');
    expect(tester.getSize(find.byType(ZoomView)), const Size(915, 412));
    expect(system.last, 'SystemUiMode.immersiveSticky');
    expect(find.byTooltip('Activer le son'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    expect(find.byTooltip('Activer le son'), findsNothing, reason: 'la barre s\'efface');
    await tester.tapAt(const Offset(450, 200));
    await settle();
    expect(find.byTooltip('Activer le son'), findsOneWidget, reason: 'un toucher la ramène');

    tester.view.physicalSize = const Size(412, 915);
    await settle();
    expect(find.byType(LiveActivityPanel), findsOneWidget);
    expect(system.last, 'SystemUiMode.edgeToEdge');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('clip de review : « Plein écran » tient quand l\'écran pivote', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('frigate/platform'), (_) async => null);
    // Comme Android : l'orientation demandée fait pivoter l'écran.
    messenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'SystemChrome.setPreferredOrientations' && (c.arguments as List).isNotEmpty) {
        final landscape = '${(c.arguments as List).first}'.contains('landscape');
        tester.view.physicalSize = landscape ? const Size(915, 412) : const Size(412, 915);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final player = VideoPlayerPlatform.instance = _Player();
    await tester.pumpWidget(
      MaterialApp(
        home: ClipPlayerScreen(
          server: _server,
          review: const ReviewView(
            id: 'r1',
            camera: 'rue',
            startTime: 1718000000,
            endTime: 1718000060,
            alert: true,
            labels: ['person'],
            zones: [],
            detections: [],
            reviewed: false,
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    await tester.tap(find.byTooltip('Plein écran'));
    await settle();
    expect(tester.view.physicalSize, const Size(915, 412), reason: 'reste à l\'horizontale');
    expect(player.streams, hasLength(1), reason: 'la vidéo continue, sans repartir du début');

    await tester.binding.handlePopRoute(); // retour : quitte le plein écran, pas la vidéo
    await settle();
    expect(tester.view.physicalSize, const Size(412, 915));
    expect(find.byTooltip('Plein écran'), findsOneWidget);
    expect(player.streams, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('télé : remonter le temps, mettre en pause et revenir au direct à la télécommande', (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('frigate/platform'), (_) async => null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('FlutterWebRTC.Method'),
      (_) async => throw PlatformException(code: 'indisponible'),
    );
    core.expired = false;
    core.clips.clear();
    final player = VideoPlayerPlatform.instance = _Player();
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => TvKeys(child: child!),
        home: LivePlayerScreen(
          server: _server,
          camera: const CameraView(name: 'rue', label: 'Rue', stream: 'rue', labels: [], zones: [], streams: []),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    Future<void> settle([int turns = 6]) async {
      for (var i = 0; i < turns; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    double now() => DateTime.now().millisecondsSinceEpoch / 1000;
    bool shown() => tester.widget<TvLiveControls>(find.byType(TvLiveControls)).visible;
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await settle();
    }

    await settle(10);
    expect(tester.getSize(find.byType(ZoomView)), const Size(960, 540), reason: 'la vidéo prend tout l\'écran');
    await tester.pump(const Duration(seconds: 7));
    expect(shown(), isFalse, reason: 'les commandes s\'effacent');

    // Trois appuis vers la gauche : 90 s en arrière, une seule vidéo ouverte.
    for (var i = 0; i < 3; i++) {
      await press(LogicalKeyboardKey.arrowLeft);
    }
    expect(shown(), isTrue);
    expect(core.clips, isEmpty, reason: 'rien n\'est chargé tant qu\'on cherche');
    await settle(20);
    expect(core.clips.toSet(), hasLength(1));
    expect(now() - core.clips.last, closeTo(90, 5));
    expect(find.text('Direct'), findsOneWidget, reason: 'bouton de retour au direct');

    // OK : pause, puis lecture.
    expect(player.playing, isTrue);
    await press(LogicalKeyboardKey.select);
    expect(player.playing, isFalse);
    await press(LogicalKeyboardKey.select);
    expect(player.playing, isTrue);

    // Touche maintenue : on remonte bien plus vite.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    for (var i = 0; i < 30; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
    await settle(20);
    expect(now() - core.clips.last, greaterThan(45 * 60));

    // Bas : les boutons ; « Direct » se rejoint et ramène au direct.
    await press(LogicalKeyboardKey.arrowDown);
    for (var i = 0; i < 6; i++) {
      await press(LogicalKeyboardKey.arrowRight);
    }
    await press(LogicalKeyboardKey.enter);
    await settle(20);
    expect(find.byTooltip('Retour au direct'), findsNothing);
    expect(find.text('Direct · MP4'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
