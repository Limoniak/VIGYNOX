import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/live.dart';
import 'package:frigate_mobile/src/rust/api/control.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/src/rust/frb_generated.dart';
import 'package:material_ui/material_ui.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Faux core : pas de WebRTC, un flux MP4, et un serveur dont la session peut expirer.
class _Core implements RustLibApi {
  bool expired = false;

  @override
  dynamic noSuchMethod(Invocation i) {
    final name = i.memberName.toString();
    if (name.contains('LiveMp4Url')) return 'http://127.0.0.1/live.mp4';
    if (name.contains('SnapshotUrl')) return 'http://127.0.0.1/x.webp';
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
  int _position = 0;

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async => _new();
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => _new();
  int _new() {
    streams.add(StreamController<VideoEvent>());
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
  Future<void> play(int playerId) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
}

void main() {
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
    final core = _Core();
    RustLib.initMock(api: core);
    final player = VideoPlayerPlatform.instance = _Player();
    await tester.pumpWidget(
      MaterialApp(
        home: LivePlayerScreen(
          server: ServerView(
            id: 1,
            name: 'Maison',
            remoteUrl: 'https://frigate.exemple.fr',
            authKind: AuthKindDto.none,
            active: true,
            hasPassword: false,
            headerNames: List.of([]),
            hasClientIdentity: false,
          ),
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

    core.expired = player.broken = true;
    player.streams.last.addError(PlatformException(code: 'VideoError', message: 'Source error'));
    await settle();
    await tester.pump(const Duration(seconds: 10));
    await settle();
    expect(find.text('Connexion SSO requise (Pangolin).'), findsOneWidget);
    expect(find.text('Se connecter'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
