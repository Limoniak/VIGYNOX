import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64;
import 'package:flutter/services.dart' show SystemChrome, SystemUiMode;
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import 'tv.dart';

import 'package:video_player/video_player.dart';

import 'actions.dart';
import 'camera_controls.dart';
import 'camera_groups.dart';
import 'debug.dart';
import 'lock.dart' show pipMode;
import 'player.dart' show VodPlayer, ZoomView, clipPadding, clockLabel, videoFullscreen, wallClock;
import 'recordings.dart';
import 'live_panel.dart';
import 'live_tv.dart';
import 'review.dart' show dayLabel, localTime;
import 'timeline.dart' show labelIcon;
import 'servers.dart' show camLabel, describeError, platform, rememberLabels, savePref, uiPrefs, EmptyList, NoServer;
import 'src/rust/api/browse.dart';
import 'src/rust/api/control.dart';
import 'src/rust/api/core.dart';
import 'ui.dart';

/// Grille des caméras : une image fixe rafraîchie, le flux vidéo s'ouvre au toucher.
class LiveScreen extends StatefulWidget {
  const LiveScreen({super.key, required this.visible, required this.server, required this.title});

  /// Faux quand un autre onglet est affiché : on arrête de rafraîchir.
  final bool visible;
  final ServerView? server;
  final Widget title;

  @override
  State<LiveScreen> createState() => _LiveScreenState();
}

class _LiveScreenState extends State<LiveScreen> {
  static const _refresh = Duration(seconds: 10);
  Future<List<CameraView>>? _cameras;
  List<CameraGroupView> _groups = [];
  String? _group; // groupe Frigate affiché, sinon toutes les caméras
  int _tick = 0;
  int _beats = 0;
  Map<String, List<String>> _active = {}; // objets en mouvement par caméra
  Map<String, CameraHealth> _health = {}; // état de chaque caméra (désactivée, sans image)
  Object? _unreachable; // serveur injoignable ou session expirée : la grille garde les dernières images
  bool _metered = false; // données mobiles : images espacées, pas de vidéo dans la grille
  // Vidéo de la grille arrêtée dès que l'app passe en arrière-plan.
  late final _lifecycle = AppLifecycleListener(onStateChange: (_) => mounted ? setState(() {}) : null);
  late final Timer _timer = Timer.periodic(_refresh, (_) async {
    final foreground = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!widget.visible || !foreground || !mounted) return;
    // Réseau facturé à l'usage : une image toutes les 30 s au lieu de 10.
    final metered = await platform.invokeMethod<bool>('metered') ?? false;
    if (mounted && metered != _metered) setState(() => _metered = metered);
    if (mounted && (!metered || ++_beats % 3 == 0)) {
      setState(() => _tick++);
      _loadActivity();
    }
  });

  Future<void> _loadActivity() async {
    final s = widget.server;
    if (s == null) return;
    try {
      final h = await serverHealth(serverId: s.id);
      if (mounted && widget.server?.id == s.id) {
        setState(() {
          _health = {for (final c in h.cameras) c.name: c};
          _unreachable = null;
        });
      }
    } catch (e) {
      if (mounted && widget.server?.id == s.id) setState(() => _unreachable = e);
    }
    try {
      final list = await activeObjects(serverId: s.id);
      if (mounted && widget.server?.id == s.id) setState(() => _active = {for (final a in list) a.camera: a.labels});
    } catch (_) {
      // Sans état temps réel (proxy sans WebSocket…), la grille reste sans indicateur.
      if (mounted && _active.isNotEmpty) setState(() => _active = {});
    }
  }

  @override
  void initState() {
    super.initState();
    _timer; // démarre le rafraîchissement
    _lifecycle;
    platform.invokeMethod<bool>('metered').then((m) {
      if (mounted && m == true) setState(() => _metered = true);
    }, onError: (_) {});
    _load();
  }

  @override
  void didUpdateWidget(LiveScreen old) {
    super.didUpdateWidget(old);
    if (widget.server?.id != old.server?.id) _load();
  }

  @override
  void dispose() {
    _timer.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _load() {
    final s = widget.server;
    _cameras = s == null ? null : listCameras(serverId: s.id).then(rememberLabels);
    _groups = [];
    _active = {};
    _health = {};
    _unreachable = null;
    _group = s == null ? null : uiPrefs['group/${s.id}'];
    if (s == null) return;
    _loadActivity();
    cameraGroups(serverId: s.id).then((g) {
      if (!mounted || widget.server?.id != s.id) return;
      setState(() {
        _groups = g;
        if (!g.any((x) => x.name == _group)) _group = null;
      });
    }, onError: (_) {}); // sans groupes, la grille montre tout
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    // Téléphone : une ou deux caméras par ligne au choix ; tablette : autant que la largeur le permet.
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final twoColumns = uiPrefs['gridColumns'] == '2';
    // Vidéo en direct dans la grille : préférence, onglet visible, app au premier plan, écran non recouvert, hors données mobiles.
    final liveVideo =
        uiPrefs['gridVideo'] != '0' &&
        widget.visible &&
        !_metered &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    return Scaffold(
      appBar: AppBar(
        title: widget.title,
        actions: [
          if (server != null && narrow)
            IconButton(
              tooltip: twoColumns ? 'Une caméra par ligne' : 'Deux caméras par ligne',
              icon: Icon(twoColumns ? Icons.view_agenda_outlined : Icons.grid_view),
              onPressed: () => setState(() => savePref('gridColumns', twoColumns ? null : '2')),
            ),
          if (server != null)
            IconButton(
              tooltip: 'Écran mural',
              icon: const Icon(Icons.tv),
              onPressed: () async {
                final all = await _cameras ?? [];
                if (!context.mounted) return;
                final members = _groups.where((g) => g.name == _group).firstOrNull?.cameras;
                final cams = arrange(server.id, members == null ? all : all.where((c) => members.contains(c.name)));
                if (cams.isEmpty) return;
                await Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => WallScreen(server: server, cameras: cams, metered: _metered),
                  ),
                );
              },
            ),
          if (server != null)
            IconButton(
              tooltip: 'Organiser la grille',
              icon: const Icon(Icons.swap_vert),
              onPressed: () async => _arrange(server, await _cameras ?? []),
            ),
          if (server != null)
            IconButton(
              tooltip: 'Groupes de caméras',
              icon: const Icon(Icons.dashboard_customize_outlined),
              onPressed: () async {
                await Navigator.of(context).push(MaterialPageRoute(builder: (_) => CameraGroupsScreen(server: server)));
                if (mounted) setState(_load);
              },
            ),
        ],
      ),
      body: server == null
          ? const NoServer()
          : FutureBuilder(
              future: _cameras,
              builder: (context, snap) {
                if (snap.hasError) {
                  return ErrorView(snap.error!, server: widget.server, onRetry: () => setState(_load));
                }
                final all = snap.data;
                if (all == null) return const Loading();
                final members = _groups.where((g) => g.name == _group).firstOrNull?.cameras;
                final cams = arrange(server.id, members == null ? all : all.where((c) => members.contains(c.name)));
                final hiddenAll = cams.isEmpty && all.isNotEmpty && members == null;
                final grid = cams.isEmpty
                    ? ListView(
                        children: [
                          hiddenAll
                              ? EmptyList('Toutes les caméras sont masquées.', onClear: () => _arrange(server, all))
                              : const Padding(
                                  padding: EdgeInsets.all(48),
                                  child: Center(child: Text('Aucune caméra active.')),
                                ),
                        ],
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: narrow && twoColumns ? MediaQuery.sizeOf(context).width / 2 - 16 : 520,
                          childAspectRatio: 16 / 9,
                          mainAxisSpacing: narrow && twoColumns ? 8 : 12,
                          crossAxisSpacing: narrow && twoColumns ? 8 : 12,
                        ),
                        itemCount: cams.length,
                        itemBuilder: (context, i) => _CameraTile(
                          server: server,
                          camera: cams[i],
                          cameras: cams,
                          tick: _tick,
                          active: _active[cams[i].name] ?? const [],
                          health: _health[cams[i].name],
                          compact: narrow && twoColumns,
                          onLongPress: () => _quickActions(server, cams[i], all),
                          liveVideo: liveVideo,
                        ),
                      );
                return Column(
                  children: [
                    if (_unreachable case final e?)
                      MaterialBanner(
                        leading: const Icon(Icons.cloud_off_outlined),
                        content: Text('${describeError(e)}\nDernières images connues.'),
                        actions: [
                          needsSignIn(e)
                              ? TextButton(onPressed: () => signIn(context, server), child: const Text('Se connecter'))
                              : TextButton(onPressed: _loadActivity, child: const Text('Réessayer')),
                        ],
                      ),
                    if (_groups.isNotEmpty)
                      SizedBox(
                        height: rowHeight(context, 48),
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          children: [
                            _groupChip('Toutes', null, null),
                            for (final g in _groups) _groupChip(g.name, g.name, g.icon),
                          ],
                        ),
                      ),
                    Expanded(
                      child: RefreshIndicator(onRefresh: () async => setState(_load), child: grid),
                    ),
                  ],
                );
              },
            ),
    );
  }

  Future<void> _arrange(ServerView server, List<CameraView> all) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArrangeCameras(server: server, cameras: all),
      ),
    );
    if (mounted) setState(() {});
  }

  /// Appui long sur une vignette : actions courantes sans ouvrir le direct.
  Future<void> _quickActions(ServerView server, CameraView camera, List<CameraView> all) async {
    final choice = await pickAction(context, camera.label, const [
      (0, Icons.tune, 'Réglages caméra'),
      (1, Icons.history, 'Enregistrements'),
      (2, Icons.download_outlined, 'Enregistrer une capture'),
      (3, Icons.notifications_paused_outlined, 'Silence des alertes 1 h'),
      (4, Icons.visibility_off_outlined, 'Masquer de la grille'),
      (5, Icons.swap_vert, 'Organiser la grille'),
    ]);
    if (!mounted || choice == null) return;
    switch (choice) {
      case 0:
        await showCameraSwitches(context, server, camera);
      case 1:
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => RecordingsScreen(server: server, camera: camera),
          ),
        );
      case 2:
        await shareMedia(
          context,
          mediaFileUrl(serverId: server.id, kind: 'latest', id: camera.name),
          '${camera.name}-${DateTime.now().millisecondsSinceEpoch ~/ 1000}.jpg',
          'image/jpeg',
          save: true,
        );
      case 3:
        await runAction(
          context,
          () => silenceCamera(serverId: server.id, camera: camera.name, minutes: 60),
          'Pas d\'alerte de ${camera.label} pendant 1 h (annulable dans Réglages)',
        );
      case 4:
        setState(() => savePref('hidden/${server.id}', {...prefList('hidden/${server.id}'), camera.name}.join('\n')));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${camera.label} masquée'),
            action: SnackBarAction(
              label: 'Annuler',
              onPressed: () => setState(
                () => savePref(
                  'hidden/${server.id}',
                  prefList('hidden/${server.id}').where((n) => n != camera.name).join('\n'),
                ),
              ),
            ),
          ),
        );
      case 5:
        await _arrange(server, all);
    }
  }

  Widget _groupChip(String label, String? group, String? icon) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: ChoiceChip(
      avatar: icon == null ? null : Icon(groupIcon(icon), size: 18),
      label: Text(label),
      selected: _group == group,
      onSelected: (_) {
        setState(() => _group = group);
        savePref('group/${widget.server!.id}', group);
      },
    ),
  );
}

class _CameraTile extends StatefulWidget {
  const _CameraTile({
    required this.server,
    required this.camera,
    required this.cameras,
    required this.tick,
    required this.active,
    this.health,
    this.compact = false,
    this.onLongPress,
    this.liveVideo = false,
    this.onTap,
  });
  final ServerView server;
  final CameraView camera;
  final List<CameraView> cameras;
  final int tick;
  final List<String> active;
  final CameraHealth? health;
  final bool compact; // deux colonnes sur téléphone : textes plus petits
  final VoidCallback? onLongPress;
  final bool liveVideo; // flux vidéo à la place de l'image rafraîchie
  final VoidCallback? onTap; // par défaut : ouvre le direct

  @override
  State<_CameraTile> createState() => _CameraTileState();
}

class _CameraTileState extends State<_CameraTile> {
  NetworkImage? _image;
  NetworkImage? _good; // dernière image affichée : reste visible si la suivante échoue
  VideoPlayerController? _video;
  bool _videoReady = false;
  RTCPeerConnection? _pc;
  RTCVideoRenderer? _renderer;
  bool _rtcReady = false;
  int _attempt = 0; // un arrêt pendant la connexion invalide l'essai en cours
  final _stall = _Stall();
  DateTime? _retryAt; // vidéo refusée : nouvel essai plus tard, un serveur redémarré doit retrouver son direct

  @override
  void initState() {
    super.initState();
    if (widget.liveVideo) _startVideo();
  }

  @override
  void didUpdateWidget(_CameraTile old) {
    super.didUpdateWidget(old);
    if ((_rtcReady || _videoReady) && widget.tick != old.tick) {
      final attempt = _attempt;
      _stall.frozen(_pc, _video).then((frozen) => frozen && attempt == _attempt ? _stopVideo() : null);
    }
    final wait = _retryAt?.isAfter(DateTime.now()) ?? false;
    if (widget.liveVideo && _video == null && _pc == null && !wait) _startVideo();
    if (!widget.liveVideo) {
      _retryAt = null;
      if (_video != null || _pc != null) _stopVideo();
    }
  }

  /// Direct WebRTC muet (faible latence), sinon flux MP4 ; si tout échoue, l'image rafraîchie reste dessous.
  Future<void> _startVideo() async {
    final attempt = ++_attempt;
    final streams = widget.camera.streams;
    // shortcut: le dernier flux déclaré dans Frigate est pris comme flux léger (souvent le secondaire) ; à rendre réglable si besoin.
    final stream = streams.length > 1 ? streams.last.stream : widget.camera.stream;
    final renderer = RTCVideoRenderer();
    RTCPeerConnection? pc;
    try {
      await renderer.initialize();
      _renderer = renderer;
      pc = await createPeerConnection({'sdpSemantics': 'unified-plan'});
      _pc = pc;
      if (attempt != _attempt) throw StateError('arrêté');
      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      pc.onTrack = (e) {
        if (e.track.kind == 'video' && e.streams.isNotEmpty) renderer.srcObject = e.streams.first;
      };
      await negotiateWebRtc(pc, widget.server.id, stream, const Duration(seconds: 8));
      if (attempt != _attempt) throw StateError('arrêté');
      // Connexion perdue plus tard : on coupe, la grille relance au prochain rafraîchissement.
      final live = pc;
      live.onConnectionState = (st) {
        if (st == RTCPeerConnectionState.RTCPeerConnectionStateFailed && identical(_pc, live)) _stopVideo();
      };
      if (mounted) setState(() => _rtcReady = true);
      return;
    } catch (_) {
      // WebRTC bloqué (Pangolin, UDP filtré…) : repli MP4.
      if (identical(_pc, pc)) _pc = null;
      if (identical(_renderer, renderer)) _renderer = null;
      await pc?.close();
      await renderer.dispose();
      if (attempt != _attempt || !mounted) return;
    }
    final video = VideoPlayerController.networkUrl(Uri.parse(liveMp4Url(serverId: widget.server.id, stream: stream)));
    _video = video;
    try {
      await video.initialize();
      await video.setVolume(0);
      await video.play();
      if (mounted && identical(_video, video)) setState(() => _videoReady = true);
      // Flux coupé plus tard : retour à l'image rafraîchie plutôt qu'une vidéo figée.
      video.addListener(() {
        if (identical(_video, video) && video.value.hasError) scheduleMicrotask(_stopVideo);
      });
    } catch (_) {
      if (identical(_video, video)) {
        _retryAt = DateTime.now().add(const Duration(minutes: 1));
        _stopVideo();
      }
    }
  }

  void _stopVideo() {
    _attempt++;
    _video?.dispose();
    _video = null;
    _pc?.close();
    _pc = null;
    _renderer?.dispose();
    _renderer = null;
    if (mounted && (_videoReady || _rtcReady)) {
      setState(() {
        _videoReady = false;
        _rtcReady = false;
      });
    }
  }

  @override
  void dispose() {
    _attempt++;
    _video?.dispose();
    _pc?.close();
    _renderer?.dispose();
    _image?.evict();
    if (_good != _image) _good?.evict();
    super.dispose();
  }

  String _active() => widget.active.map((l) => labelName(label: l)).join(', ');

  ImageProvider _current() {
    final base = snapshotUrl(serverId: widget.server.id, camera: widget.camera.name, height: 360);
    final url = '$base&t=${widget.tick}'; // nouvelle URL à chaque tick : contourne le cache
    if (_image?.url != url) {
      if (_image != _good) _image?.evict(); // au plus deux images en mémoire par caméra
      _image = NetworkImage(url);
    }
    return _image!;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final h = widget.health;
    final status = h == null || h.online ? null : (h.disabled ? 'Désactivée' : 'Pas d\'image');
    return FocusRing(
      radius: 24,
      child: Semantics(
        button: true,
        label: [
          'Caméra ${widget.camera.label}',
          ?status,
          if (widget.active.isNotEmpty) 'en ce moment : ${_active()}',
          'ouvrir le direct',
        ].join(', '),
        child: Material(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onLongPress: widget.onLongPress,
            onTap:
                widget.onTap ??
                () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        LivePlayerScreen(server: widget.server, camera: widget.camera, cameras: widget.cameras),
                  ),
                ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image(
                  image: _current(),
                  fit: BoxFit.cover,
                  gaplessPlayback: true, // garde l'image précédente pendant le chargement
                  frameBuilder: (context, child, frame, _) {
                    if (frame != null && _good != _image) {
                      if (_good != null) _good!.evict();
                      _good = _image;
                    }
                    return child;
                  },
                  errorBuilder: (_, _, _) => _good == null
                      ? Icon(Icons.videocam_off_outlined, color: colors.outline, size: 40)
                      : Image(image: _good!, fit: BoxFit.cover),
                ),
                if (_rtcReady && _renderer != null)
                  RTCVideoView(_renderer!, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
                if (!_rtcReady && _videoReady && _video != null)
                  FittedBox(
                    fit: BoxFit.cover,
                    clipBehavior: Clip.hardEdge,
                    child: SizedBox(
                      width: _video!.value.size.width,
                      height: _video!.value.size.height,
                      child: VideoPlayer(_video!),
                    ),
                  ),
                if (status != null)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(100)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        child: Text(
                          status,
                          style: TextStyle(color: Colors.white, fontSize: widget.compact ? 11 : 13),
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  left: widget.compact ? 6 : 12,
                  right: widget.compact ? 6 : 12,
                  bottom: widget.compact ? 6 : 12,
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(100)),
                      child: Padding(
                        padding: widget.compact
                            ? const EdgeInsets.symmetric(horizontal: 8, vertical: 3)
                            : const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        child: Text(
                          widget.camera.label,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white, fontSize: widget.compact ? 12 : null),
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.active.isNotEmpty)
                  Positioned(
                    left: status == null ? (widget.compact ? 6 : 56) : 96,
                    right: widget.compact ? 6 : 12,
                    top: widget.compact ? 6 : 12,
                    child: Align(
                      alignment: Alignment.topRight,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: colors.error, borderRadius: BorderRadius.circular(100)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.directions_run, size: 16, color: colors.onError),
                              if (!widget.compact) const SizedBox(width: 4),
                              if (!widget.compact)
                                Flexible(
                                  child: Text(
                                    _active(),
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: colors.onError),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Images décodées d'après les statistiques WebRTC ; null si elles ne le disent pas. Pas les octets reçus : ils
/// arrivent aussi quand l'appareil ne sait pas décoder le flux.
int? videoFrames(List<StatsReport> stats) {
  for (final r in stats) {
    if (r.type != 'inbound-rtp' || (r.values['kind'] ?? r.values['mediaType']) != 'video') continue;
    return int.tryParse('${r.values['framesDecoded']}');
  }
  return null;
}

/// Image figée sans que la connexion le dise (caméra débranchée, flux terminé) : vrai si [progress] n'a pas avancé
/// depuis l'appel précédent pour la même [source]. En MP4, `isCompleted` ne dit rien : toujours vrai sans durée.
class _Stall {
  Object? _source;
  Object? _last;

  Future<bool> check(Object source, Future<Object?> progress) async {
    final now = await progress.catchError((_) => null);
    final stalled = identical(source, _source) && now != null && now == _last;
    _source = source;
    _last = now;
    return stalled;
  }

  /// Un seul des deux lecteurs est ouvert à la fois.
  Future<bool> frozen(RTCPeerConnection? pc, VideoPlayerController? video) async {
    if (pc != null) return check(pc, pc.getStats().then(videoFrames));
    if (video != null) return check(video, video.position);
    return false;
  }
}

enum _Mode { connecting, webrtc, mp4, failed }

/// Direct plein écran : WebRTC (faible latence), sinon flux MP4 via le proxy du core.
class LivePlayerScreen extends StatefulWidget {
  const LivePlayerScreen({super.key, required this.server, required this.camera, this.cameras = const []});
  final ServerView server;
  final CameraView camera;

  /// Caméras de la grille : le titre permet de passer de l'une à l'autre.
  final List<CameraView> cameras;

  @override
  State<LivePlayerScreen> createState() => _LivePlayerScreenState();
}

class _LivePlayerScreenState extends State<LivePlayerScreen> {
  // Lecteurs ouverts : en changeant de caméra, l'ancien est fermé après l'ouverture du nouveau.
  static int _open = 0;
  static const _webrtcTimeout = Duration(seconds: 8);
  final _renderer = RTCVideoRenderer();
  late final Future<void> _rendererReady = _renderer.initialize();
  RTCPeerConnection? _pc;
  VideoPlayerController? _video;
  _Mode _mode = _Mode.connecting;
  String? _error;
  final _stall = _Stall();
  Object? _failure; // cause de l'échec côté serveur, si elle est connue
  bool _muted = uiPrefs['liveSound'] != '1'; // préférence « Son du direct activé »
  // Dernière réponse WebRTC sans audio : go2rtc ne transmet en WebRTC que l'Opus et le G.711,
  // une caméra en AAC n'a de son qu'en MP4.
  bool _webrtcNoAudio = false;
  bool _disposed = false;
  bool _talk = false; // interphone : micro envoyé à la caméra (WebRTC seulement)
  MediaStream? _mic;
  PtzInfo? _ptz; // capacités PTZ, si la caméra en a
  bool _showPtz = false;
  late String _stream = widget.camera.stream; // flux go2rtc affiché (principal, secondaire…)
  static const _history = 12 * 3600.0; // durée de la chronologie sous le direct
  static double _nowSecs() => DateTime.now().millisecondsSinceEpoch / 1000;
  double _historyTo = _nowSecs();
  double _aspect = 16 / 9; // proportions du flux, connues une fois la vidéo reçue
  double? _replayAt; // revoit l'enregistrement depuis cet instant, à la place du direct
  double _replayEnd = 0; // fin du clip de la revue, fixée à son ouverture (l'URL ne doit pas changer)
  final _seek = ValueNotifier<double>(0); // déplacement dans le clip ouvert, sans le recharger
  final _paused = ValueNotifier(false); // relecture en pause (télé)
  final _tvFocus = FocusNode(debugLabel: 'frise');
  bool _tvList = false; // télé : liste des événements ouverte à droite
  final _replayTime = ValueNotifier<double?>(null); // heure lue pendant la revue
  String? _recording; // événement manuel en cours (bouton « Enregistrer »)
  DateTime? _recordingSince;
  Timer? _recordingTick;
  static const _recordingMax = Duration(minutes: 30); // arrêt par Frigate si l'app ne l'arrête pas
  DateTime? _day; // jour choisi au calendrier ; null : les dernières heures
  List<ReviewView> _reviews = const []; // reviews de la chronologie, pour les objets à l'instant lu
  List<String> _liveLabels = const []; // objets en mouvement sur la caméra, en direct
  // Avance la chronologie chaque minute (et la recharge).
  late final Timer _historyTimer = Timer.periodic(const Duration(minutes: 1), (_) {
    if (!_disposed && !_away) setState(() => _historyTo = _nowSecs());
  });
  int _beats = 0; // battements de 10 s : les miniatures du bandeau changent tous les trois
  late final Timer _activityTimer = Timer.periodic(const Duration(seconds: 10), (_) {
    if (_away) return;
    _beats++;
    _loadActivity();
    _watchLive();
  });

  // Écran éteint ou autre app : tout s'arrête, vidéo et micro compris, et reprend au retour.
  bool _away = false;
  int _run = 0; // une pause ou un nouvel essai invalide la connexion en cours
  late final _life = AppLifecycleListener(onHide: _leave, onShow: _return);

  Future<void> _leave() async {
    _away = true;
    if (_replayAt != null) return; // la revue se met en pause seule
    _run++;
    setState(() {
      _mode = _Mode.connecting;
      _talk = false;
    });
    final video = _video;
    _video = null;
    await _closeWebRtc();
    await video?.dispose();
  }

  void _return() {
    if (!_away) return;
    _away = false;
    setState(() => _historyTo = _nowSecs());
    if (_replayAt == null) _start();
    _loadActivity();
  }

  // Téléphone à l'horizontale : la vidéo seule ; la barre s'efface et revient au toucher.
  final _playerKey = GlobalKey(); // le lecteur survit à la rotation et à la petite fenêtre
  bool _fullscreen = false, _bars = true;
  Timer? _hideBars;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final fullscreen = isTv || videoFullscreen(context);
    if (fullscreen == _fullscreen) return;
    _fullscreen = fullscreen;
    SystemChrome.setEnabledSystemUIMode(fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    _showBars();
  }

  void _showBars() {
    _hideBars?.cancel();
    if (!_bars) setState(() => _bars = true);
    if (!_fullscreen || MediaQuery.accessibleNavigationOf(context)) return;
    _hideBars = Timer(Duration(seconds: isTv ? 6 : 4), () {
      if (_disposed) return;
      // Télé : jamais sous un menu ou une boîte ouverte, ni quand une autre commande sert.
      if (isTv && (_tvList || _showPtz || !(ModalRoute.of(context)?.isCurrent ?? true))) return _showBars();
      _hideNow();
    });
  }

  void _hideNow() {
    setState(() => _bars = false);
    if (isTv && _tvFocus.context != null) _tvFocus.requestFocus();
  }

  void _setTvList(bool open) {
    setState(() => _tvList = open);
    _showBars();
    if (!open) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) _tvFocus.requestFocus();
      });
    }
  }

  double get _to => _day == null ? _historyTo : math.min(_dayStart(1), _historyTo);
  double get _from => _day == null ? _historyTo - _history : _dayStart(0);
  double _dayStart(int plus) => DateTime(_day!.year, _day!.month, _day!.day + plus).millisecondsSinceEpoch / 1000;

  Future<void> _loadActivity() async {
    if (_disposed || _replayAt != null) return;
    try {
      final list = await activeObjects(serverId: widget.server.id);
      final labels = list.where((a) => a.camera == widget.camera.name).expand((a) => a.labels).toList();
      if (!_disposed) setState(() => _liveLabels = labels);
    } catch (_) {
      // Sans état temps réel (proxy sans WebSocket…) : pas d'objets affichés.
    }
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    // Jours enregistrés seulement (selon la conservation réglée dans Frigate) ; sans réponse, l'année passée.
    Set<DateTime>? recorded;
    try {
      final tz = await platform.invokeMethod<String>('timezone') ?? 'UTC';
      final days = await recordingDays(serverId: widget.server.id, camera: widget.camera.name, timezone: tz);
      recorded = {for (final d in days) DateTime(d.year, d.month, d.day)};
    } catch (_) {}
    if (_disposed || !mounted) return;
    final today = DateTime(now.year, now.month, now.day);
    final shown = recorded == null || recorded.isEmpty ? null : {...recorded, today};
    final initial = _day ?? today;
    final day = await pickDate(
      context: context,
      initialDate: shown == null || shown.contains(initial) ? initial : today,
      firstDate: shown?.reduce((a, b) => a.isBefore(b) ? a : b) ?? now.subtract(const Duration(days: 365)),
      lastDate: now,
      selectableDayPredicate: shown == null ? null : (d) => shown.contains(DateTime(d.year, d.month, d.day)),
      helpText: 'Jour de la chronologie',
    );
    if (day == null || _disposed) return;
    setState(() => _day = DateUtils.isSameDay(day, now) ? null : day);
  }

  @override
  void initState() {
    super.initState();
    _open++;
    platform.invokeMethod('keepScreenOn', true);
    platform.invokeMethod('setPip', true); // en quittant l'app, le direct continue en petite fenêtre
    _renderer.onResize = () => _setAspect(_renderer.videoWidth / _renderer.videoHeight);
    _start();
    _historyTimer;
    _activityTimer;
    _life;
    _loadActivity();
    ptzInfo(serverId: widget.server.id, camera: widget.camera.name).then((p) {
      if (!_disposed && (p.features.isNotEmpty || p.presets.isNotEmpty)) setState(() => _ptz = p);
    }, onError: (_) {}); // pas de PTZ : rien à afficher
  }

  void _setAspect(double a) {
    // Caméra très large (fisheye) ou verticale : bornée pour laisser de la place à la chronologie.
    if (a.isFinite && a > 0 && !_disposed) setState(() => _aspect = a.clamp(1.0, 3.6));
  }

  /// Revoit l'enregistrement depuis l'instant touché sur la chronologie (un peu avant), à la place du direct.
  /// [lead] : secondes revues avant l'instant visé (toucher imprécis) ; 0 en faisant défiler la frise.
  Future<void> _replay(double at, {double lead = 10}) async {
    final start = at - lead;
    _paused.value = false;
    if (start >= _nowSecs() - 15) return _backToLive(); // instant trop récent : rien d'enregistré encore
    final wasLive = _replayAt == null;
    final open = _replayAt;
    // Faire défiler dans le clip déjà ouvert : s'y déplacer plutôt que le recharger.
    if (open != null && start >= open && start < _replayEnd - 5) {
      _replayTime.value = start;
      _seek.value = start;
      return;
    }
    setState(() {
      _replayEnd = math.min(start + 3600, _nowSecs());
      _replayAt = start;
      _replayTime.value = start;
      _mode = _Mode.connecting; // plus de direct affiché (WebRTC / MP4) pendant la revue
    });
    if (!wasLive) return;
    // Le direct s'arrête pendant la revue : une seule vidéo à la fois sur le réseau.
    await _closeWebRtc();
    final video = _video;
    _video = null;
    await video?.dispose();
  }

  Future<void> _backToLive() async {
    if (_replayAt == null) return;
    setState(() => _replayAt = null);
    platform.invokeMethod('keepScreenOn', true); // le lecteur de la revue l'a coupé en se fermant
    await _start();
  }

  /// Ferme la connexion en cours et relance le direct (autre flux, micro…).
  Future<void> _restart() async {
    await _closeWebRtc();
    final video = _video;
    _video = null;
    await video?.dispose();
    await _start();
  }

  /// Widget d'écran d'accueil pour cette caméra (Android demande confirmation).
  Future<void> _pinWidget() async {
    final ok = await platform.invokeMethod<bool>('pinWidget', {
      'server': widget.server.id.toInt(),
      'camera': widget.camera.name,
    });
    if (ok != true && mounted) {
      say(context, 'Ajout impossible ici : appui long sur l\'écran d\'accueil › Widgets › Frigate.');
    }
  }

  /// Icône d'écran d'accueil qui ouvre directement le direct de cette caméra.
  Future<void> _pinShortcut() async {
    final ok = await platform.invokeMethod<bool>('pinShortcut', {
      'server': widget.server.id.toInt(),
      'camera': widget.camera.name,
      'label': widget.camera.label,
    });
    if (ok != true && mounted) {
      say(context, 'Votre écran d\'accueil ne permet pas d\'ajouter de raccourci.');
    }
  }

  /// Enregistrer : événement manuel dans Frigate (visible ensuite dans Review), arrêté au deuxième appui,
  /// en quittant l'écran, ou par Frigate au bout de [_recordingMax].
  Future<void> _toggleRecording() async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String m) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
    final id = _recording;
    try {
      if (id == null) {
        final started = await startManualEvent(
          serverId: widget.server.id,
          camera: widget.camera.name,
          maxSeconds: _recordingMax.inSeconds,
        );
        if (_disposed) return;
        setState(() {
          _recording = started;
          _recordingSince = DateTime.now();
        });
        _recordingTick = Timer.periodic(const Duration(seconds: 1), (_) {
          if (_disposed) return;
          final since = _recordingSince;
          if (since != null && DateTime.now().difference(since) >= _recordingMax) return _recordingDone();
          setState(() {}); // durée affichée
        });
        say('Enregistrement lancé (${_recordingMax.inMinutes} min au plus)');
      } else {
        _recordingDone();
        await endManualEvent(serverId: widget.server.id, eventId: id);
        say('Enregistrement arrêté : il est dans Review');
      }
    } catch (e) {
      say(describeError(e));
    }
  }

  void _recordingDone() {
    _recordingTick?.cancel();
    if (!_disposed) {
      setState(() {
        _recording = null;
        _recordingSince = null;
      });
    }
  }

  /// Choix du flux go2rtc (principal, secondaire…).
  Future<void> _pickStream() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Flux'),
        children: [
          for (final s in widget.camera.streams)
            ListTile(
              leading: Icon(s.stream == _stream ? Icons.check : null),
              title: Text(s.label),
              selected: s.stream == _stream,
              onTap: () => Navigator.pop(context, s.stream),
            ),
        ],
      ),
    );
    if (picked != null && picked != _stream) await _switchStream(picked);
  }

  Future<void> _switchStream(String stream) async {
    if (stream == _stream) return;
    setState(() => _stream = stream);
    await _restart();
  }

  /// Relance le direct avec ou sans micro : go2rtc négocie le retour audio à la connexion.
  Future<void> _toggleTalk() async {
    setState(() => _talk = !_talk);
    await _restart();
    if (_talk && _mode != _Mode.webrtc && mounted) {
      setState(() => _talk = false);
      say(context, 'Interphone indisponible : il faut une connexion WebRTC.');
    }
  }

  /// Toutes les 10 s : relance un direct en échec, repère une image figée. Rien en arrière-plan, où Android met en pause.
  Future<void> _watchLive() async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (_disposed || (state != AppLifecycleState.resumed && !pipMode.value)) return;
    if (_mode == _Mode.failed) return _start();
    if (_mode == _Mode.connecting) return;
    final pc = _pc, video = _video;
    if (await _stall.frozen(pc, video) && identical(_pc, pc) && identical(_video, video)) await _lost();
  }

  /// Direct coupé en cours de route : le dire, plutôt qu'une image figée. [_activityTimer] relance.
  Future<void> _lost() async {
    if (_disposed || _replayAt != null || _mode == _Mode.connecting) return;
    setState(() {
      _mode = _Mode.failed;
      _error = 'Direct interrompu. Reconnexion…';
    });
    final video = _video;
    _video = null;
    await _closeWebRtc();
    await video?.dispose();
  }

  Future<void> _start() async {
    if (_disposed || _away) return;
    final run = ++_run;
    setState(() {
      _mode = _Mode.connecting;
      _error = null;
      _failure = null;
    });
    // Son demandé mais absent du WebRTC : direct en MP4, qui transporte l'AAC.
    final soundViaMp4 = _webrtcNoAudio && !_muted && !_talk;
    try {
      if (soundViaMp4) throw StateError('son via MP4');
      await _startWebRtc(run);
      if (run != _run) return;
      // Revue lancée pendant la connexion : le direct attendra le retour.
      if (_replayAt != null) return await _closeWebRtc();
      if (!_disposed) setState(() => _mode = _Mode.webrtc);
      return;
    } catch (_) {
      if (run != _run) return; // la pause ou l'essai suivant a déjà fermé celui-ci
      // WebRTC passe mal par Pangolin (UDP) : repli MP4, sans bruit pour l'utilisateur.
      await _closeWebRtc();
    }
    if (_disposed || _replayAt != null || run != _run) return;
    final video = VideoPlayerController.networkUrl(Uri.parse(liveMp4Url(serverId: widget.server.id, stream: _stream)));
    _video = video;
    try {
      await video.initialize();
      await video.setVolume(_muted ? 0 : 1);
      await video.play();
      _setAspect(video.value.aspectRatio);
      if (_replayAt != null && identical(_video, video)) {
        _video = null;
        return await video.dispose();
      }
      if (_disposed || !identical(_video, video)) return;
      setState(() => _mode = _Mode.mp4);
      video.addListener(() {
        if (identical(_video, video) && video.value.hasError) scheduleMicrotask(_lost);
      });
    } catch (_) {
      if (!identical(_video, video)) return; // écran fermé, autre flux ou revue lancée entre-temps
      _video = null;
      video.dispose().ignore(); // le message n'attend pas sa fermeture
      // Le lecteur ne sait pas pourquoi : serveur injoignable, session expirée, ou ce flux seulement.
      Object? reason;
      try {
        await checkServer(id: widget.server.id);
      } catch (e) {
        reason = e;
      }
      if (_disposed || _replayAt != null || run != _run) return;
      setState(() {
        _mode = _Mode.failed;
        _failure = reason;
        _error = reason == null ? 'Cette caméra n\'envoie pas d\'image. Nouvel essai…' : describeError(reason);
      });
    }
  }

  Future<void> _startWebRtc(int run) async {
    await _rendererReady;
    // Son du direct au volume média ; mode « appel » seulement pour l'interphone (annulation d'écho).
    await Helper.setAndroidAudioConfiguration(
      _talk ? AndroidAudioConfiguration.communication : AndroidAudioConfiguration.media,
    );
    final pc = await createPeerConnection({'sdpSemantics': 'unified-plan'});
    if (run != _run) {
      await pc.close();
      throw StateError('interrompu');
    }
    _pc = pc;
    if (_disposed) throw StateError('écran fermé'); // dispose() fermera _pc
    await pc.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );
    if (_talk) {
      // flutter_webrtc demande la permission micro à Android.
      final mic = await navigator.mediaDevices.getUserMedia({'audio': true, 'video': false});
      if (run != _run) {
        for (final t in mic.getTracks()) {
          await t.stop();
        }
        await mic.dispose();
        throw StateError('interrompu');
      }
      _mic = mic;
      await pc.addTransceiver(
        track: mic.getAudioTracks().first,
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv, streams: [mic]),
      );
    } else {
      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
    }
    pc.onTrack = (e) {
      if (e.track.kind == 'video' && e.streams.isNotEmpty) _renderer.srcObject = e.streams.first;
      if (e.track.kind == 'audio') e.track.enabled = !_muted;
    };
    final answer = await negotiateWebRtc(pc, widget.server.id, _stream, _webrtcTimeout, frames: !_talk);
    _webrtcNoAudio = !sdpHasAudio(answer);
    pc.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed && identical(_pc, pc)) _lost();
    };
  }

  Future<void> _closeWebRtc() async {
    final pc = _pc;
    _pc = null;
    // Sans connexion, le lecteur peut ne pas être initialisé : y toucher ferait échouer le repli MP4.
    if (pc != null) _renderer.srcObject = null;
    await pc?.close();
    final mic = _mic;
    _mic = null;
    for (final t in mic?.getTracks() ?? <MediaStreamTrack>[]) {
      await t.stop(); // libère le micro
    }
    await mic?.dispose();
  }

  Future<void> _toggleMute() async {
    setState(() => _muted = !_muted);
    final toMp4 = !_muted && _mode == _Mode.webrtc,
        backToWebRtc = _muted && _mode == _Mode.mp4 && !_undecodable.contains('${widget.server.id}/$_stream');
    if (_webrtcNoAudio && !_talk && (toMp4 || backToWebRtc)) {
      // Son activé sans audio WebRTC : passage en MP4 ; son coupé : retour au WebRTC, plus réactif.
      if (!_muted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Son de la caméra non transmis en WebRTC (AAC) : direct en MP4, avec un léger retard.'),
          ),
        );
      }
      return _restart();
    }
    for (final r in await _pc?.getReceivers() ?? <RTCRtpReceiver>[]) {
      if (r.track?.kind == 'audio') r.track!.enabled = !_muted;
    }
    await _video?.setVolume(_muted ? 0 : 1);
  }

  @override
  void dispose() {
    if (--_open == 0) {
      platform.invokeMethod('keepScreenOn', false);
      platform.invokeMethod('setPip', false);
      if (_fullscreen) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    _disposed = true;
    _hideBars?.cancel();
    _historyTimer.cancel();
    _activityTimer.cancel();
    _life.dispose();
    _recordingTick?.cancel();
    final recording = _recording;
    if (recording != null) {
      endManualEvent(serverId: widget.server.id, eventId: recording).ignore(); // sinon Frigate l'arrête au plafond
    }
    _replayTime.dispose();
    _paused.dispose();
    _tvFocus.dispose();
    _seek.dispose();
    _closeWebRtc().whenComplete(() => _rendererReady.then((_) => _renderer.dispose(), onError: (_) {}));
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    final swipe = widget.cameras.length > 1 ? _swipeCamera : null;
    final at = _replayAt;
    final Widget content = at != null
        ? VodPlayer(
            key: ValueKey(at),
            url: reviewClipUrl(
              serverId: widget.server.id,
              camera: widget.camera.name,
              startTime: at,
              endTime: _replayEnd,
            ),
            startTime: at - clipPadding,
            seek: _seek,
            paused: isTv ? _paused : null,
            onTime: (t) {
              if (!_disposed) _replayTime.value = t;
            },
          )
        : switch (_mode) {
            _Mode.webrtc => ZoomView(onSwipe: swipe, child: RTCVideoView(_renderer)),
            _Mode.mp4 when video != null => ZoomView(
              onSwipe: swipe,
              child: Center(
                child: AspectRatio(
                  aspectRatio: video.value.aspectRatio,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      VideoPlayer(video),
                      // Image arrêtée faute de données : le montrer.
                      ValueListenableBuilder(
                        valueListenable: video,
                        builder: (_, v, _) => v.isBuffering ? const Loading() : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            _Mode.failed => _swipeArea(
              swipe,
              Center(
                // Défilable : message long, police agrandie ou petit écran ne débordent pas.
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _error ?? 'Flux indisponible',
                        style: const TextStyle(color: Colors.white),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      needsSignIn(_failure)
                          ? FilledButton.icon(
                              onPressed: () => signIn(context, widget.server, onDone: _start),
                              icon: const Icon(Icons.login),
                              label: const Text('Se connecter'),
                            )
                          : FilledButton.tonal(onPressed: _start, child: const Text('Réessayer')),
                    ],
                  ),
                ),
              ),
            ),
            _ => _swipeArea(swipe, const Loading()),
          };
    final player = KeyedSubtree(key: _playerKey, child: content);
    return ValueListenableBuilder(
      valueListenable: pipMode,
      // Petite fenêtre : la vidéo seule.
      builder: (context, pip, _) => pip ? ColoredBox(color: Colors.black, child: player) : _full(player),
    );
  }

  Widget _full(Widget player) {
    final bar = AppBar(
      // Posée sur la vidéo en plein écran : un voile la garde lisible.
      backgroundColor: _fullscreen ? Colors.black54 : Colors.transparent,
      foregroundColor: Colors.white,
      titleTextStyle: videoTitle(context),
      title: widget.cameras.length < 2
          ? _title(Text(widget.camera.label))
          : PopupMenuButton<CameraView>(
              tooltip: 'Changer de caméra',
              onSelected: _switchTo,
              itemBuilder: (_) => [
                for (final c in widget.cameras)
                  CheckedPopupMenuItem(value: c, checked: c.name == widget.camera.name, child: Text(c.label)),
              ],
              child: _title(
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text(widget.camera.label)),
                    const Icon(Icons.arrow_drop_down),
                  ],
                ),
              ),
            ),
      actions: [
        if (_replayAt != null)
          IconButton(
            tooltip: 'Retour au direct',
            onPressed: _backToLive,
            icon: const Icon(Icons.sensors),
            color: Colors.redAccent,
          ),
        IconButton(tooltip: 'Choisir le jour', icon: const Icon(Icons.calendar_month_outlined), onPressed: _pickDay),
        IconButton(
          tooltip: _recording == null ? 'Enregistrer' : 'Arrêter l\'enregistrement',
          onPressed: _toggleRecording,
          icon: Icon(_recording == null ? Icons.fiber_manual_record_outlined : Icons.stop_circle_outlined),
          color: _recording == null ? null : Colors.redAccent,
        ),
        IconButton(
          tooltip: _muted ? 'Activer le son' : 'Couper le son',
          onPressed: _toggleMute,
          icon: Icon(_muted ? Icons.volume_off : Icons.volume_up),
        ),
        if ((_mode == _Mode.webrtc || _talk) && !isTv)
          IconButton(
            tooltip: _talk ? 'Couper l\'interphone' : 'Parler (interphone)',
            onPressed: _toggleTalk,
            icon: Icon(_talk ? Icons.mic : Icons.mic_none),
            color: _talk ? Colors.redAccent : null,
          ),
        if (_ptz != null)
          IconButton(
            tooltip: _showPtz ? 'Masquer les commandes PTZ' : 'Commandes PTZ',
            onPressed: () => setState(() => _showPtz = !_showPtz),
            icon: Icon(_showPtz ? Icons.control_camera : Icons.open_with),
          ),
        PopupMenuButton<int>(
          tooltip: 'Plus',
          onSelected: (i) => switch (i) {
            0 => showCameraSwitches(context, widget.server, widget.camera),
            3 => _pinWidget(),
            10 => _pinShortcut(),
            5 || 6 => shareMedia(
              context,
              mediaFileUrl(serverId: widget.server.id, kind: 'latest', id: widget.camera.name),
              '${widget.camera.name}-${DateTime.now().millisecondsSinceEpoch ~/ 1000}.jpg',
              'image/jpeg',
              save: i == 6,
            ),
            7 => platform.invokeMethod('enterPip'),
            8 => _pickStream(),
            9 => _quickClip(),
            4 => runAction(
              context,
              () => silenceCamera(serverId: widget.server.id, camera: widget.camera.name, minutes: 60),
              'Pas d\'alerte de ${widget.camera.label} pendant 1 h (annulable dans Réglages)',
            ),
            _ => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => i == 1
                    ? RecordingsScreen(server: widget.server, camera: widget.camera)
                    : DebugScreen(server: widget.server, camera: widget.camera),
              ),
            ),
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 7,
              child: ListTile(leading: Icon(Icons.picture_in_picture_alt_outlined), title: Text('Image dans l\'image')),
            ),
            if (widget.camera.streams.length > 1)
              const PopupMenuItem(
                value: 8,
                child: ListTile(leading: Icon(Icons.hd_outlined), title: Text('Flux')),
              ),
            const PopupMenuItem(
              value: 9,
              child: ListTile(
                leading: Icon(Icons.movie_creation_outlined),
                title: Text('Garder les dernières minutes'),
              ),
            ),
            const PopupMenuItem(
              value: 5,
              child: ListTile(leading: Icon(Icons.share_outlined), title: Text('Partager une capture')),
            ),
            const PopupMenuItem(
              value: 6,
              child: ListTile(leading: Icon(Icons.download_outlined), title: Text('Enregistrer une capture')),
            ),
            const PopupMenuItem(
              value: 2,
              child: ListTile(leading: Icon(Icons.bug_report_outlined), title: Text('Vue debug')),
            ),
            const PopupMenuItem(
              value: 4,
              child: ListTile(
                leading: Icon(Icons.notifications_paused_outlined),
                title: Text('Silence des alertes 1 h'),
              ),
            ),
            if (!isTv)
              const PopupMenuItem(
                value: 3,
                child: ListTile(leading: Icon(Icons.widgets_outlined), title: Text('Widget sur l\'écran d\'accueil')),
              ),
            if (!isTv)
              const PopupMenuItem(
                value: 10,
                child: ListTile(leading: Icon(Icons.add_to_home_screen), title: Text('Raccourci vers ce direct')),
              ),
            const PopupMenuItem(
              value: 0,
              child: ListTile(leading: Icon(Icons.tune), title: Text('Réglages caméra')),
            ),
            const PopupMenuItem(
              value: 1,
              child: ListTile(leading: Icon(Icons.history), title: Text('Enregistrements')),
            ),
          ],
        ),
      ],
    );
    final over = _fullscreen && !_tvList; // la liste, elle, se range sous la barre
    final screen = Listener(
      onPointerDown: _fullscreen ? (_) => _showBars() : null,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: PreferredSize(
          preferredSize: bar.preferredSize,
          child: Visibility(
            visible: _bars,
            maintainState: true,
            child: bar,
          ), // état gardé : un menu ouvert reste valable
        ),
        extendBodyBehindAppBar: over,
        body: SafeArea(top: !over, child: _body(player)),
      ),
    );
    if (!isTv) return screen;
    return PopScope(
      canPop: !_tvList,
      onPopInvokedWithResult: (popped, _) => popped ? null : _setTvList(false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, _) {
          _showBars(); // tant qu'on appuie, les commandes restent
          return KeyEventResult.ignored;
        },
        child: screen,
      ),
    );
  }

  /// Clip rapide : export Frigate des dernières minutes du direct, sans passer par les enregistrements.
  Future<void> _quickClip() async {
    final minutes = await pickAction(context, 'Garder les dernières minutes', const [
      (1, Icons.movie_creation_outlined, 'La dernière minute'),
      (5, Icons.movie_creation_outlined, 'Les 5 dernières minutes'),
      (15, Icons.movie_creation_outlined, 'Les 15 dernières minutes'),
    ]);
    if (minutes == null || !mounted) return;
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    await exportRange(context, widget.server, widget.camera.name, now - minutes * 60, now);
  }

  /// Sans vidéo (connexion, panne) : glisser change aussi de caméra.
  Widget _swipeArea(void Function(int)? swipe, Widget child) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onHorizontalDragEnd: swipe == null
        ? null
        : (d) {
            final v = d.primaryVelocity ?? 0;
            if (v.abs() > 300) swipe(v < 0 ? 1 : -1);
          },
    child: child,
  );

  /// Glisser sur la vidéo : caméra suivante ou précédente de la grille.
  void _swipeCamera(int direction) {
    final cams = widget.cameras;
    final i = cams.indexWhere((c) => c.name == widget.camera.name);
    if (cams.length < 2 || i < 0) return;
    _switchTo(cams[(i + direction) % cams.length]);
  }

  void _switchTo(CameraView c) => Navigator.of(context).pushReplacement(
    PageRouteBuilder(
      pageBuilder: (_, _, _) => LivePlayerScreen(server: widget.server, camera: c, cameras: widget.cameras),
    ),
  );

  /// Autres caméras de la grille, en miniatures sous la vidéo (comme Tender) : toucher pour y passer.
  Widget _cameraStrip() => SizedBox(
    height: 96,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      children: [
        for (final c in widget.cameras)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Semantics(
              button: true,
              selected: c.name == widget.camera.name,
              label: 'Caméra ${c.label}',
              child: FocusRing(
                radius: 8,
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: c.name == widget.camera.name ? null : () => _switchTo(c),
                  child: ExcludeSemantics(
                    child: Column(
                      children: [
                        Container(
                          width: 96,
                          height: 54,
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: c.name == widget.camera.name ? Border.all(color: Colors.white, width: 2) : null,
                          ),
                          child: Image.network(
                            '${snapshotUrl(serverId: widget.server.id, camera: c.name, height: 120)}&t=${_beats ~/ 3}',
                            fit: BoxFit.cover,
                            cacheWidth: 192,
                            gaplessPlayback: true, // garde l'image précédente pendant le chargement
                            errorBuilder: (_, _, _) => const ColoredBox(color: Colors.white10),
                          ),
                        ),
                        const SizedBox(height: 2),
                        SizedBox(
                          width: 96,
                          child: Text(
                            c.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white70, fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  /// Titre et, dessous, le serveur (et le jour choisi).
  Widget _title(Widget camera) {
    final day = _day;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        camera,
        Text(
          day == null ? widget.server.name : '${widget.server.name} · ${dayLabel(day, DateTime.now())}',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70),
        ),
      ],
    );
  }

  /// Sur la vidéo : « Direct » ou le jour et l'heure lus, avec les objets présents.
  Widget _stamp() => ValueListenableBuilder(
    valueListenable: _replayTime,
    builder: (context, played, _) {
      final at = _replayAt;
      final t = played ?? at;
      final labels = at == null || t == null ? _liveLabels : (reviewAt(_reviews, t, _to)?.labels ?? const <String>[]);
      final when = at == null || t == null
          ? switch (_mode) {
              _Mode.webrtc => 'Direct',
              _Mode.mp4 => 'Direct · MP4', // repli quand WebRTC ne passe pas
              _Mode.connecting => 'Connexion…',
              _Mode.failed => 'Interrompu',
            }
          : '${dayLabel(localTime(t), DateTime.now())} · ${wallClock(localTime(t))}';
      final stamp = Semantics(
        label: labels.isEmpty ? when : '$when, ${labels.map((l) => labelName(label: l)).join(', ')}',
        child: ExcludeSemantics(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Text(when, style: const TextStyle(color: Colors.white, fontSize: 12)),
                ),
              ),
              for (final l in labels.toSet())
                Container(
                  margin: const EdgeInsets.only(left: 6),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(color: Colors.amber, borderRadius: BorderRadius.circular(6)),
                  child: Icon(labelIcon(l), size: 16, color: Colors.black87),
                ),
            ],
          ),
        ),
      );
      final since = _recordingSince;
      final rec = since == null
          ? null
          : Semantics(
              label: 'Enregistrement en cours',
              excludeSemantics: true,
              child: Container(
                margin: const EdgeInsets.only(left: 6),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(color: Colors.redAccent, borderRadius: BorderRadius.circular(8)),
                child: Text(
                  '● ${clockLabel(DateTime.now().difference(since))}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            );
      // Retour au direct : dans la barre du haut, pour ne rien poser de plus sur la vidéo.
      return rec == null ? stamp : Row(mainAxisSize: MainAxisSize.min, children: [stamp, rec]);
    },
  );

  /// Vidéo et chronologie des dernières heures, comme Frigate : dessous en portrait, à droite en paysage.
  /// Commandes PTZ ouvertes : la vidéo seule (la croix a besoin de la place).
  Widget _body(Widget player) {
    final ptz = _showPtz && _ptz != null;
    final video = Stack(
      children: [
        Positioned.fill(child: player),
        Positioned(
          left: 12,
          top: _fullscreen && !_tvList ? MediaQuery.viewPaddingOf(context).top + kToolbarHeight + 8 : 12,
          child: Visibility(visible: _bars || _recording != null, child: _stamp()),
        ),
        if (ptz)
          Positioned(
            right: 16,
            bottom: 16,
            child: PtzPad(server: widget.server, camera: widget.camera, info: _ptz!),
          ),
      ],
    );
    if (ptz || (_fullscreen && !isTv)) return video;
    if (isTv && !_tvList) {
      return Stack(
        children: [
          Positioned.fill(child: video),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ValueListenableBuilder(
              valueListenable: _replayTime,
              builder: (context, played, _) => TvLiveControls(
                server: widget.server,
                camera: widget.camera.name,
                from: _from,
                to: _to,
                live: _replayAt == null,
                pastDay: _day != null,
                played: played ?? _replayAt,
                paused: _paused,
                reviews: _reviews,
                visible: _bars,
                focusNode: _tvFocus,
                onKey: _showBars,
                onHide: _hideNow,
                onSeek: (at) => _replay(at, lead: 0),
                onLive: () {
                  setState(() => _day = null);
                  _backToLive();
                },
                onList: () => _setTvList(true),
                onReviews: (r) {
                  if (!_disposed) setState(() => _reviews = r);
                },
              ),
            ),
          ),
        ],
      );
    }
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    final timeline = ValueListenableBuilder(
      valueListenable: _replayTime,
      builder: (context, played, _) => LiveActivityPanel(
        server: widget.server,
        camera: widget.camera.name,
        from: _from,
        to: _to,
        now: _replayAt == null ? (_day == null ? _historyTo : null) : (played ?? _replayAt),
        onSeek: _replay,
        // Frise ramenée en haut (à la minute près, l'heure de fin avance chaque minute) : le direct.
        onScrub: (t) => t >= _historyTo - 30 ? _backToLive() : _replay(t, lead: 0),
        onReviews: (r) {
          if (!_disposed) setState(() => _reviews = r);
        },
      ),
    );
    if (portrait) {
      return Column(
        children: [
          AspectRatio(aspectRatio: _aspect, child: video),
          if (widget.cameras.length > 1) _cameraStrip(),
          Expanded(child: timeline),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: video),
        SizedBox(
          width: (MediaQuery.sizeOf(context).width * 0.32).clamp(320, 420), // onglets nommés sur tablette
          child: timeline,
        ),
      ],
    );
  }
}

/// Vrai si la réponse SDP accepte une piste audio (ligne m=audio au port non nul, pas « inactive »).
/// Nombre de colonnes qui donne les plus grandes vignettes 16/9 pour [n] caméras sur [size], sans défilement.
int wallColumns(int n, Size size) {
  var best = 1;
  var bestWidth = 0.0;
  for (var c = 1; c <= n; c++) {
    final rows = (n + c - 1) ~/ c;
    final width = math.min(size.width / c, size.height / rows * 16 / 9);
    if (width > bestWidth) {
      best = c;
      bestWidth = width;
    }
  }
  return best;
}

/// Écran mural : toutes les caméras sur un écran, en plein écran, sans mise en veille
/// (vieille tablette en moniteur). Toucher une caméra l'agrandit, toucher encore revient à toutes.
class WallScreen extends StatefulWidget {
  const WallScreen({super.key, required this.server, required this.cameras, this.metered = false});
  final ServerView server;
  final List<CameraView> cameras;
  final bool metered;

  @override
  State<WallScreen> createState() => _WallScreenState();
}

class _WallScreenState extends State<WallScreen> {
  int _tick = 0;
  String? _focus;
  late final _lifecycle = AppLifecycleListener(onStateChange: (_) => mounted ? setState(() {}) : null);
  late final Timer _timer = Timer.periodic(const Duration(seconds: 10), (_) {
    if (!mounted || !appVisible) return;
    // Le lecteur plein écran coupe ce réglage en se fermant : on le remet.
    platform.invokeMethod('keepScreenOn', true);
    setState(() => _tick++);
  });

  @override
  void initState() {
    super.initState();
    _timer;
    _lifecycle;
    platform.invokeMethod('keepScreenOn', true);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    _timer.cancel();
    _lifecycle.dispose();
    platform.invokeMethod('keepScreenOn', false);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final liveVideo =
        uiPrefs['gridVideo'] != '0' &&
        !widget.metered &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final shown = _focus == null ? widget.cameras : widget.cameras.where((c) => c.name == _focus).toList();
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final columns = wallColumns(shown.length, box.biggest);
            final rows = (shown.length + columns - 1) ~/ columns;
            final width = math.min(box.maxWidth / columns, box.maxHeight / rows * 16 / 9);
            return Center(
              child: Wrap(
                children: [
                  for (final c in shown)
                    SizedBox(
                      key: ValueKey(c.name),
                      width: width,
                      height: width * 9 / 16,
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: _CameraTile(
                          server: widget.server,
                          camera: c,
                          cameras: widget.cameras,
                          tick: _tick,
                          active: const [],
                          compact: columns > 2,
                          liveVideo: liveVideo,
                          onTap: () => setState(() => _focus = _focus == null ? c.name : null),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

bool sdpHasAudio(String sdp) {
  for (final section in sdp.split(RegExp(r'\r?\n(?=m=)')).skip(1)) {
    if (!section.startsWith('m=audio ')) continue;
    if (section.startsWith('m=audio 0 ') || section.contains('a=inactive')) continue;
    return true;
  }
  return false;
}

List<String> prefList(String key) => (uiPrefs[key] ?? '').split('\n').where((n) => n.isNotEmpty).toList();

/// Caméras dans l'ordre choisi par l'utilisateur (les nouvelles à la fin, dans l'ordre de Frigate), sans les masquées.
List<CameraView> arrange(PlatformInt64 serverId, Iterable<CameraView> cameras) {
  final order = prefList('order/$serverId');
  final hidden = prefList('hidden/$serverId').toSet();
  final list = cameras.where((c) => !hidden.contains(c.name)).toList();
  int rank(CameraView c) {
    final i = order.indexOf(c.name);
    return i < 0 ? order.length + list.indexOf(c) : i;
  }

  final ranks = {for (final c in list) c.name: rank(c)};
  return list..sort((a, b) => ranks[a.name]!.compareTo(ranks[b.name]!));
}

/// Ordre et visibilité des caméras de la grille, gardés sur le téléphone.
class ArrangeCameras extends StatefulWidget {
  const ArrangeCameras({super.key, required this.server, required this.cameras});
  final ServerView server;
  final List<CameraView> cameras;

  @override
  State<ArrangeCameras> createState() => _ArrangeCamerasState();
}

class _ArrangeCamerasState extends State<ArrangeCameras> {
  late final String _orderKey = 'order/${widget.server.id}', _hiddenKey = 'hidden/${widget.server.id}';
  late List<String> _names;
  late Set<String> _hidden;

  @override
  void initState() {
    super.initState();
    final hidden = prefList(_hiddenKey).toSet();
    // Ordre courant, masquées comprises (« arrange » les retire : on les remet à leur place d'origine).
    final order = prefList(_orderKey);
    _names = widget.cameras.map((c) => c.name).toList()
      ..sort((a, b) {
        int r(String n) =>
            order.contains(n) ? order.indexOf(n) : order.length + widget.cameras.indexWhere((c) => c.name == n);
        return r(a).compareTo(r(b));
      });
    _hidden = hidden.intersection(_names.toSet());
  }

  void _save() {
    savePref(_orderKey, _names.join('\n'));
    savePref(_hiddenKey, _hidden.isEmpty ? null : _hidden.join('\n'));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Organiser la grille')),
      body: SafeArea(
        top: false,
        child: ReorderableListView(
          header: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Glissez une caméra pour la déplacer. Décochez-la pour la masquer de la grille.'),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => setState(() {
                      _names = widget.cameras.map((c) => c.name).toList();
                      _hidden.clear();
                      savePref(_orderKey, null);
                      savePref(_hiddenKey, null);
                    }),
                    child: const Text('Ordre de Frigate'),
                  ),
                ),
              ],
            ),
          ),
          onReorderItem: (from, to) => setState(() {
            _names.insert(to, _names.removeAt(from));
            _save();
          }),
          children: [
            for (final n in _names)
              CheckboxListTile(
                key: ValueKey(n),
                value: !_hidden.contains(n),
                title: Text(camLabel(n)),
                secondary: const Icon(Icons.drag_handle),
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (v) => setState(() {
                  v == true ? _hidden.remove(n) : _hidden.add(n);
                  _save();
                }),
              ),
          ],
        ),
      ),
    );
  }
}

/// Flux connectés en WebRTC mais que cet appareil n'a pas su décoder : MP4 directement.
// shortcut: oubliés à la fermeture de l'app ; à enregistrer si l'attente au premier essai gêne.
final _undecodable = <String>{};

/// Offre complète à go2rtc (pas de trickle ICE), réponse appliquée, puis attente de la connexion et, si [frames],
/// de la première image : un boîtier TV peut recevoir le flux sans savoir le décoder (écran noir).
/// Rend la réponse SDP. Les pistes et `onTrack` sont à poser avant l'appel.
Future<String> negotiateWebRtc(
  RTCPeerConnection pc,
  PlatformInt64 serverId,
  String stream,
  Duration timeout, {
  bool frames = true,
}) async {
  final key = '$serverId/$stream';
  if (frames && _undecodable.contains(key)) throw StateError('flux non décodable');
  final connected = Completer<void>();
  pc.onConnectionState = (s) {
    if (connected.isCompleted) return;
    if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) connected.complete();
    if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) connected.completeError('échec ICE');
  };
  final gathered = Completer<void>();
  pc.onIceGatheringState = (s) {
    if (s == RTCIceGatheringState.RTCIceGatheringStateComplete && !gathered.isCompleted) gathered.complete();
  };
  await pc.setLocalDescription(await pc.createOffer());
  await gathered.future.timeout(const Duration(seconds: 3), onTimeout: () {});
  final offer = (await pc.getLocalDescription())!.sdp!;
  final answer = await webrtcAnswer(serverId: serverId, stream: stream, offerSdp: offer);
  await pc.setRemoteDescription(RTCSessionDescription(answer, 'answer'));
  await connected.future.timeout(timeout);
  // 6 s : plus que l'écart habituel entre deux images complètes. Connexion fermée entre-temps : getStats échoue.
  for (var i = 0; frames && (videoFrames(await pc.getStats()) ?? 0) == 0; i++) {
    if (i == 30) {
      // Encore connecté : c'est le décodage, pas le réseau.
      if (pc.connectionState == RTCPeerConnectionState.RTCPeerConnectionStateConnected) _undecodable.add(key);
      throw StateError('aucune image décodée');
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return answer;
}
