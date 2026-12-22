import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'review.dart' show decimal;
import 'servers.dart' show describeError, platform;
import 'tv.dart' show isTv;
import 'ui.dart';

const _speeds = [0.5, 1.0, 2.0, 4.0, 8.0];

/// Marge ajoutée avant le début par `review_clip_url` (core Rust) : la vidéo commence là.
const clipPadding = 4.0;

/// « 03:07 », « 1:03:07 ».
String clockLabel(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
}

/// « 14:32:05 ».
String wallClock(DateTime t) => [t.hour, t.minute, t.second].map((v) => v.toString().padLeft(2, '0')).join(':');

/// Lecteur vidéo (HLS Frigate ou MP4 d'export) via le proxy du core.
/// - toucher : affiche ou masque les commandes (masquées seules pendant la lecture) ;
/// - double toucher à gauche / à droite : −10 s / +10 s ; au milieu ou pincer : zoom ;
/// - barre de lecture avec l'heure réelle si `startTime` est connu ; vitesse ; plein écran.
class VodPlayer extends StatefulWidget {
  const VodPlayer({
    super.key,
    required this.url,
    this.hls = true,
    this.startTime,
    this.timeline,
    this.back = false,
    this.onTime,
    this.seek,
    this.paused,
  });
  final String url;
  final bool hls;

  /// Heure Unix de la première image, pour afficher l'heure réelle.
  final double? startTime;

  /// Frise sous la vidéo (en portrait, avec [startTime]) : reçoit l'heure lue et de quoi s'y déplacer.
  final Widget Function(double now, void Function(double at) seek)? timeline;

  /// Flèche de retour avec les commandes : l'écran n'a plus de barre du haut (téléphone à l'horizontale).
  final bool back;

  /// Heure réelle lue (avec [startTime]), à chaque avancée de la vidéo.
  final ValueChanged<double>? onTime;

  /// Heure réelle où se placer (avec [startTime]), à chaque changement.
  final ValueListenable<double>? seek;

  /// Pause commandée de l'extérieur : le lecteur n'affiche alors aucune commande à lui.
  final ValueListenable<bool>? paused;

  @override
  State<VodPlayer> createState() => _VodPlayerState();
}

class _VodPlayerState extends State<VodPlayer> {
  VideoPlayerController? _video;
  Object? _error;
  late bool _controls = widget.paused == null;
  bool _fullscreen = false;
  Timer? _hide;
  double? _dragging; // position (ms) pendant le glissement de la barre
  String? _flash; // « −10 s » affiché brièvement après un double toucher

  @override
  void initState() {
    super.initState();
    platform.invokeMethod('keepScreenOn', true);
    widget.seek?.addListener(_seekTo);
    widget.paused?.addListener(_setPaused);
    _open();
  }

  void _setPaused() => widget.paused!.value ? _video?.pause() : _video?.play();

  void _seekTo() {
    final v = _video, start = widget.startTime, at = widget.seek?.value;
    if (v == null || start == null || at == null || !v.value.isInitialized) return;
    v.seekTo(Duration(milliseconds: ((at - start) * 1000).round()));
  }

  @override
  void didUpdateWidget(VodPlayer old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _open();
  }

  Future<void> _open() async {
    final old = _video;
    _video = null;
    setState(() => _error = null);
    await old?.dispose();
    try {
      final video = VideoPlayerController.networkUrl(
        Uri.parse(widget.url),
        formatHint: widget.hls ? VideoFormat.hls : null,
      );
      _video = video;
      video.addListener(() {
        // Coupure en pleine lecture : sans cela, la vidéo resterait figée sans explication.
        if (mounted && identical(_video, video) && video.value.hasError && _error == null) {
          return setState(() => _error = StateError(video.value.errorDescription ?? 'lecture interrompue'));
        }
        final start = widget.startTime;
        if (start != null) widget.onTime?.call(start + video.value.position.inMilliseconds / 1000);
      });
      await video.initialize();
      if (!(widget.paused?.value ?? false)) await video.play();
      if (mounted) setState(() {});
      _scheduleHide();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    _hide?.cancel();
    widget.seek?.removeListener(_seekTo);
    widget.paused?.removeListener(_setPaused);
    platform.invokeMethod('keepScreenOn', false);
    if (_fullscreen) _setFullscreen(false);
    _video?.dispose();
    super.dispose();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted && (_video?.value.isPlaying ?? false) && _dragging == null) setState(() => _controls = false);
    });
  }

  void _showControls() {
    if (widget.paused != null) return;
    setState(() => _controls = true);
    _scheduleHide();
  }

  Future<void> _seekBy(int seconds) async {
    final v = _video;
    if (v == null) return;
    final target = v.value.position + Duration(seconds: seconds);
    await v.seekTo(target < Duration.zero ? Duration.zero : target);
    setState(() => _flash = seconds < 0 ? '−${-seconds} s' : '+$seconds s');
    Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _flash = null);
    });
  }

  Future<void> _setFullscreen(bool on) async {
    _fullscreen = on;
    if (on) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
      await SystemChrome.setPreferredOrientations([]); // rend la rotation libre
    }
    if (mounted) setState(() {});
  }

  String _timeLabel(Duration position) {
    final start = widget.startTime;
    if (start == null) return clockLabel(position);
    return wallClock(DateTime.fromMillisecondsSinceEpoch((start * 1000).round() + position.inMilliseconds));
  }

  /// Retour : quitte d'abord le plein écran.
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_fullscreen,
    onPopInvokedWithResult: (popped, _) => popped ? null : _setFullscreen(false),
    // Télécommande : une touche ramène les commandes effacées, sans agir sur le bouton invisible.
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (!isTv || widget.paused != null || event is KeyUpEvent) return KeyEventResult.ignored;
        final hidden = !_controls && event.logicalKey != LogicalKeyboardKey.goBack;
        _showControls();
        return hidden ? KeyEventResult.handled : KeyEventResult.ignored;
      },
      child: _content(context),
    ),
  );

  Widget _content(BuildContext context) {
    final video = _video;
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                describeError(_error!),
                style: const TextStyle(color: Colors.white),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: _open, child: const Text('Réessayer')),
            ],
          ),
        ),
      );
    }
    if (video == null || !video.value.isInitialized) return const Loading();
    final start = widget.startTime, timeline = widget.timeline;
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    if (start == null || timeline == null || !portrait || _fullscreen) return _view(video);
    return Column(
      children: [
        Expanded(child: _view(video)),
        ValueListenableBuilder(
          valueListenable: video,
          builder: (context, v, _) => timeline(
            start + v.position.inMilliseconds / 1000,
            (at) => video.seekTo(Duration(milliseconds: ((at - start) * 1000).round().clamp(0, _end(v)))),
          ),
        ),
      ],
    );
  }

  Widget _view(VideoPlayerController video) {
    return LayoutBuilder(
      builder: (context, box) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _controls ? setState(() => _controls = false) : _showControls(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ZoomView(
              // Tiers gauche / droit : −10 s / +10 s ; milieu : zoom.
              onSideDoubleTap: (x) {
                final side = x < box.maxWidth / 3 ? -10 : (x > box.maxWidth * 2 / 3 ? 10 : 0);
                if (side != 0) _seekBy(side);
                return side != 0;
              },
              child: Center(
                child: AspectRatio(aspectRatio: video.value.aspectRatio, child: VideoPlayer(video)),
              ),
            ),
            ValueListenableBuilder(
              valueListenable: video,
              builder: (context, v, _) => Stack(
                fit: StackFit.expand,
                children: [
                  if (v.isBuffering) const Loading(),
                  if (_flash != null)
                    Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(100)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                          child: Text(_flash!, style: const TextStyle(color: Colors.white, fontSize: 20)),
                        ),
                      ),
                    ),
                  AnimatedOpacity(
                    opacity: _controls ? 1 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: IgnorePointer(
                      ignoring: !_controls,
                      child: Stack(
                        children: [
                          _overlay(video, v),
                          if (widget.back && !_fullscreen)
                            const Positioned(
                              left: 4,
                              top: 4,
                              child: BackButton(
                                color: Colors.white,
                                style: ButtonStyle(backgroundColor: WidgetStatePropertyAll(Colors.black45)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Fin de la vidéo en ms ; durée inconnue (donnée négative par Android) : pas de borne.
  static int _end(VideoPlayerValue v) => v.duration > Duration.zero ? v.duration.inMilliseconds : 1 << 40;

  Widget _overlay(VideoPlayerController video, VideoPlayerValue v) {
    final total = v.duration.inMilliseconds.toDouble();
    final pos = _dragging ?? v.position.inMilliseconds.clamp(0, _end(v)).toDouble();
    final ended = total > 0 && v.position >= v.duration && !v.isPlaying;
    const white = TextStyle(color: Colors.white);
    return Align(
      alignment: Alignment.bottomCenter,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Colors.black87],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 24, 8, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(_timeLabel(Duration(milliseconds: pos.round())), style: white),
                  Expanded(
                    child: Slider(
                      value: total <= 0 ? 0 : pos,
                      max: total <= 0 ? 1 : total,
                      onChangeStart: (_) => _hide?.cancel(),
                      onChanged: total <= 0 ? null : (x) => setState(() => _dragging = x),
                      onChangeEnd: (x) async {
                        await video.seekTo(Duration(milliseconds: x.round()));
                        if (mounted) setState(() => _dragging = null);
                        _scheduleHide();
                      },
                    ),
                  ),
                  Text(widget.startTime == null ? clockLabel(v.duration) : _timeLabel(v.duration), style: white),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Reculer de 10 s',
                    color: Colors.white,
                    onPressed: () => _seekBy(-10),
                    icon: const Icon(Icons.replay_10),
                  ),
                  IconButton.filled(
                    tooltip: ended ? 'Revoir' : (v.isPlaying ? 'Pause' : 'Lecture'),
                    iconSize: 32,
                    onPressed: () async {
                      if (ended) await video.seekTo(Duration.zero);
                      v.isPlaying ? await video.pause() : await video.play();
                      _showControls();
                    },
                    icon: Icon(ended ? Icons.replay : (v.isPlaying ? Icons.pause : Icons.play_arrow)),
                  ),
                  IconButton(
                    tooltip: 'Avancer de 10 s',
                    color: Colors.white,
                    onPressed: () => _seekBy(10),
                    icon: const Icon(Icons.forward_10),
                  ),
                  PopupMenuButton<double>(
                    tooltip: 'Vitesse',
                    onSelected: video.setPlaybackSpeed,
                    itemBuilder: (_) => [
                      for (final s in _speeds)
                        CheckedPopupMenuItem(value: s, checked: s == v.playbackSpeed, child: Text('×${_speedText(s)}')),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text('×${_speedText(v.playbackSpeed)}', style: white),
                    ),
                  ),
                  if (_fullscreen || !videoFullscreen(context))
                    IconButton(
                      tooltip: _fullscreen ? 'Quitter le plein écran' : 'Plein écran',
                      color: Colors.white,
                      onPressed: () => _setFullscreen(!_fullscreen),
                      icon: Icon(_fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _speedText(double s) => s % 1 == 0 ? s.toStringAsFixed(0) : decimal(s);

/// Écran noir avec un lecteur : enregistrements, clips d'objets, exports. En paysage, la vidéo seule.
class VodScreen extends StatelessWidget {
  const VodScreen({
    super.key,
    required this.title,
    required this.subtitle,
    required this.url,
    this.hls = true,
    this.startTime,
    this.actions = const [],
    this.timeline,
  });
  final String title;
  final String subtitle;
  final String url;
  final bool hls;
  final double? startTime;
  final List<Widget> actions;
  final Widget Function(double now, void Function(double at) seek)? timeline;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: videoFullscreen(context)
          ? null
          : AppBar(
              backgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              titleTextStyle: videoTitle(context),
              title: Text(title),
              actions: actions,
              bottom: PreferredSize(
                preferredSize: Size.fromHeight(rowHeight(context, 20)),
                child: Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            ),
      body: HideSystemBars(
        child: SafeArea(
          child: VodPlayer(
            url: url,
            hls: hls,
            startTime: startTime,
            timeline: timeline,
            back: videoFullscreen(context) && !isTv,
          ),
        ),
      ),
    );
  }
}

/// Téléphone en paysage : vidéo seule, sans barre. Une tablette garde sa barre (retour, actions).
bool videoFullscreen(BuildContext context) =>
    MediaQuery.orientationOf(context) == Orientation.landscape && MediaQuery.sizeOf(context).shortestSide < 600;

/// Masque les barres d'Android tant que le téléphone est à l'horizontale.
class HideSystemBars extends StatefulWidget {
  const HideSystemBars({super.key, required this.child});
  final Widget child;

  @override
  State<HideSystemBars> createState() => _HideSystemBarsState();
}

class _HideSystemBarsState extends State<HideSystemBars> {
  // « Review suivante » : le nouvel écran s'ouvre avant que l'ancien se ferme.
  static _HideSystemBarsState? _owner;
  bool _hidden = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final hide = videoFullscreen(context);
    if (hide == _hidden) return;
    _hidden = hide;
    if (hide) _owner = this;
    SystemChrome.setEnabledSystemUIMode(hide ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  }

  @override
  void dispose() {
    if (_hidden && _owner == this) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Zoom d'une vidéo : pincer, double toucher pour zoomer ×3 sur le point touché (ou revenir),
/// bouton pour revenir à la vue entière. `onSideDoubleTap` peut prendre le double toucher (vrai = traité).
class ZoomView extends StatefulWidget {
  const ZoomView({super.key, required this.child, this.onSideDoubleTap, this.onSwipe});
  final Widget child;
  final bool Function(double x)? onSideDoubleTap;

  /// Glissement horizontal d'un doigt sans zoom : 1 vers la gauche (suivant), -1 vers la droite.
  final void Function(int direction)? onSwipe;

  @override
  State<ZoomView> createState() => _ZoomViewState();
}

class _ZoomViewState extends State<ZoomView> {
  final _zoom = TransformationController();
  Offset _tapAt = Offset.zero;
  Offset _swipe = Offset.zero;
  bool _oneFinger = true;

  bool get _zoomed => _zoom.value.getMaxScaleOnAxis() > 1.01;

  @override
  void initState() {
    super.initState();
    _zoom.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _doubleTap() {
    if (!_zoomed && (widget.onSideDoubleTap?.call(_tapAt.dx) ?? false)) return;
    const s = 3.0;
    _zoom.value = _zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(-_tapAt.dx * (s - 1), -_tapAt.dy * (s - 1), 0, 1)
            ..scaleByDouble(s, s, 1, 1));
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          onDoubleTapDown: (d) => _tapAt = d.localPosition,
          onDoubleTap: _doubleTap,
          child: InteractiveViewer(
            transformationController: _zoom,
            maxScale: 8,
            onInteractionStart: (d) {
              _swipe = Offset.zero;
              _oneFinger = d.pointerCount == 1;
            },
            onInteractionUpdate: (d) {
              _swipe += d.focalPointDelta;
              if (d.pointerCount > 1) _oneFinger = false;
            },
            onInteractionEnd: (_) {
              final dx = _swipe.dx;
              if (widget.onSwipe != null && _oneFinger && !_zoomed && dx.abs() > 80 && dx.abs() > 2 * _swipe.dy.abs()) {
                widget.onSwipe!(dx < 0 ? 1 : -1);
              }
            },
            child: widget.child,
          ),
        ),
        if (_zoomed)
          Positioned(
            top: 8,
            right: 8,
            child: ActionChip(
              avatar: const Icon(Icons.zoom_out_map, size: 18),
              label: Text('×${decimal(_zoom.value.getMaxScaleOnAxis())}'),
              tooltip: 'Vue entière',
              onPressed: () => _zoom.value = Matrix4.identity(),
            ),
          ),
      ],
    );
  }
}
