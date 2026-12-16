import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'servers.dart' show describeError, platform;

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
/// - double toucher à gauche / à droite : −10 s / +10 s ; pincer : zoom ;
/// - barre de lecture avec l'heure réelle si `startTime` est connu ; vitesse ; plein écran.
class VodPlayer extends StatefulWidget {
  const VodPlayer({super.key, required this.url, this.hls = true, this.startTime});
  final String url;
  final bool hls;

  /// Heure Unix de la première image, pour afficher l'heure réelle.
  final double? startTime;

  @override
  State<VodPlayer> createState() => _VodPlayerState();
}

class _VodPlayerState extends State<VodPlayer> {
  VideoPlayerController? _video;
  Object? _error;
  bool _controls = true;
  bool _fullscreen = false;
  Timer? _hide;
  double? _dragging; // position (ms) pendant le glissement de la barre
  String? _flash; // « −10 s » affiché brièvement après un double toucher
  Offset? _tapAt;

  @override
  void initState() {
    super.initState();
    platform.invokeMethod('keepScreenOn', true);
    _open();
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
      await video.initialize();
      await video.play();
      if (mounted) setState(() {});
      _scheduleHide();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    _hide?.cancel();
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

  @override
  Widget build(BuildContext context) {
    final video = _video;
    if (_error != null) {
      return Center(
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
      );
    }
    if (video == null || !video.value.isInitialized) return const Center(child: CircularProgressIndicator());
    return LayoutBuilder(
      builder: (context, box) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _controls ? setState(() => _controls = false) : _showControls(),
        onDoubleTapDown: (d) => _tapAt = d.localPosition,
        onDoubleTap: () {
          final x = _tapAt?.dx ?? box.maxWidth / 2;
          if (x < box.maxWidth / 3) _seekBy(-10);
          if (x > box.maxWidth * 2 / 3) _seekBy(10);
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            InteractiveViewer(
              maxScale: 6,
              child: Center(
                child: AspectRatio(aspectRatio: video.value.aspectRatio, child: VideoPlayer(video)),
              ),
            ),
            ValueListenableBuilder(
              valueListenable: video,
              builder: (context, v, _) => Stack(
                fit: StackFit.expand,
                children: [
                  if (v.isBuffering) const Center(child: CircularProgressIndicator()),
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
                    child: IgnorePointer(ignoring: !_controls, child: _overlay(video, v)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _overlay(VideoPlayerController video, VideoPlayerValue v) {
    final total = v.duration.inMilliseconds.toDouble();
    final pos = _dragging ?? v.position.inMilliseconds.clamp(0, v.duration.inMilliseconds).toDouble();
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

String _speedText(double s) => s.toStringAsFixed(s % 1 == 0 ? 0 : 1);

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
  });
  final String title;
  final String subtitle;
  final String url;
  final bool hls;
  final double? startTime;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: landscape
          ? null
          : AppBar(
              backgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              title: Text(title),
              actions: actions,
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(20),
                child: Text(subtitle, style: const TextStyle(color: Colors.white70)),
              ),
            ),
      body: SafeArea(
        child: VodPlayer(url: url, hls: hls, startTime: startTime),
      ),
    );
  }
}
