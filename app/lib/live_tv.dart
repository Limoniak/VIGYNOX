import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'player.dart' show wallClock;
import 'review.dart' show dayLabel, localTime;
import 'src/rust/api/core.dart';
import 'timeline.dart';

double _nowSecs() => DateTime.now().millisecondsSinceEpoch / 1000;

/// Commandes du direct sur une télé, posées en bas de la vidéo : gauche et droite se déplacent dans le temps, OK met
/// en pause, haut et bas vont aux boutons. L'écran les efface seul ([visible]) ; la frise garde alors la sélection et
/// une touche les ramène.
class TvLiveControls extends StatefulWidget {
  const TvLiveControls({
    super.key,
    required this.server,
    required this.camera,
    required this.from,
    required this.to,
    required this.live,
    required this.pastDay,
    required this.played,
    required this.paused,
    required this.reviews,
    required this.visible,
    required this.focusNode,
    required this.onKey,
    required this.onHide,
    required this.onSeek,
    required this.onLive,
    required this.onList,
    required this.onReviews,
  });
  final ServerView server;
  final String camera;
  final double from, to;

  /// Vrai si le direct est affiché, faux pendant une relecture.
  final bool live;

  /// Un jour passé est choisi au calendrier : la frise s'arrête à la fin de ce jour.
  final bool pastDay;
  final double? played;
  final ValueNotifier<bool> paused;
  final List<ReviewView> reviews;
  final bool visible;
  final FocusNode focusNode;
  final VoidCallback onKey, onHide, onLive, onList;
  final void Function(double at) onSeek;
  final void Function(List<ReviewView> reviews) onReviews;

  @override
  State<TvLiveControls> createState() => _TvLiveControlsState();
}

class _TvLiveControlsState extends State<TvLiveControls> {
  double? _target; // instant visé, avant que la vidéo ne s'y place
  Timer? _settle;
  int _held = 0; // répétitions de la touche maintenue

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  double get _end => widget.pastDay ? widget.to : _nowSecs();
  double get _base => _target ?? (widget.live ? _end : widget.played ?? _end);

  /// Un appui : 30 s. Touche maintenue : 1 min, puis 3 min par répétition.
  void _step(int direction, {required bool repeat}) {
    _held = repeat ? _held + 1 : 0;
    final step = _held == 0 ? 30 : (_held < 20 ? 60 : 180);
    setState(() => _target = (_base + direction * step).clamp(widget.from, _end));
    // La vidéo ne se recharge qu'une fois l'instant choisi, pas à chaque appui.
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 700), () {
      final at = _target!;
      setState(() => _target = null);
      if (!widget.pastDay && at >= _nowSecs() - 15) return widget.onLive();
      widget.onSeek(at);
    });
  }

  /// Événement voisin, vu dès 5 s avant son début. Déjà dedans depuis un moment : « Précédent » le reprend.
  void _event(ReviewView r) {
    _settle?.cancel();
    setState(() => _target = null);
    widget.onSeek(r.startTime - 5);
  }

  void _pause() => widget.paused.value = !widget.paused.value;

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final hidden = !widget.visible;
    final key = event.logicalKey;
    final direction = switch (key) {
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.mediaRewind => -1,
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.mediaFastForward => 1,
      _ => 0,
    };
    final ok = key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter;
    final vertical = key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown;
    if (direction == 0 && !ok && !vertical && key != LogicalKeyboardKey.mediaPlayPause) return KeyEventResult.ignored;
    widget.onKey();
    if (direction != 0) {
      _step(direction, repeat: event is KeyRepeatEvent);
    } else if (vertical) {
      return hidden ? KeyEventResult.handled : KeyEventResult.ignored; // visible : passer aux boutons
    } else if (event is KeyDownEvent) {
      if (!widget.live) {
        _pause();
      } else if (!hidden) {
        widget.onHide();
      }
    }
    return KeyEventResult.handled;
  }

  static String _ago(double secs) {
    final m = secs ~/ 60;
    if (m < 1) return 'il y a ${secs.round()} s';
    return m < 60 ? 'il y a $m min' : 'il y a ${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.live && _target == null;
    final at = _base;
    final when = live
        ? (widget.pastDay ? dayLabel(localTime(at - 1), DateTime.now()) : 'Direct')
        : '${dayLabel(localTime(at), DateTime.now())} · ${wallClock(localTime(at))} · ${_ago(_nowSecs() - at)}';
    // Du plus récent au plus ancien.
    final before = widget.reviews.where((r) => r.startTime < at - 2).firstOrNull;
    final after = live ? null : widget.reviews.where((r) => r.startTime > at + 6).lastOrNull;
    return Theme(
      data: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Theme.of(context).colorScheme.primary,
          brightness: Brightness.dark,
        ),
        textButtonTheme: Theme.of(context).textButtonTheme,
      ),
      child: AnimatedOpacity(
        opacity: widget.visible ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Colors.black87],
            ),
          ),
          child: Padding(
            // Marge : beaucoup de télés rognent les bords de l'image.
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Text(
                        when,
                        style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          at <= widget.from
                              ? 'Plus loin : choisissez un jour en haut'
                              : live
                              ? 'Flèche gauche : remonter le temps'
                              : 'Gauche : reculer · Droite : avancer · OK : pause',
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white70),
                        ),
                      ),
                    ],
                  ),
                ),
                Focus(
                  focusNode: widget.focusNode,
                  autofocus: true,
                  onKeyEvent: _onKey,
                  child: ListenableBuilder(
                    listenable: widget.focusNode,
                    builder: (context, child) => DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          width: 3,
                          color: widget.focusNode.hasPrimaryFocus
                              ? Theme.of(context).colorScheme.primary
                              : Colors.transparent,
                        ),
                      ),
                      child: child,
                    ),
                    child: ActivityTimeline(
                      server: widget.server,
                      camera: widget.camera,
                      from: widget.from,
                      to: widget.to,
                      now: at,
                      window: 2 * 3600,
                      scale: 60,
                      onSeek: widget.onSeek,
                      onReviews: widget.onReviews,
                    ),
                  ),
                ),
                Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _button(Icons.skip_previous, 'Précédent', before == null ? null : () => _event(before)),
                      if (!widget.live)
                        ValueListenableBuilder(
                          valueListenable: widget.paused,
                          builder: (_, paused, _) =>
                              _button(paused ? Icons.play_arrow : Icons.pause, paused ? 'Lecture' : 'Pause', _pause),
                        ),
                      _button(Icons.skip_next, 'Suivant', after == null ? null : () => _event(after)),
                      _button(Icons.view_list_outlined, 'Événements', widget.onList),
                      if (!widget.live || widget.pastDay) _button(Icons.sensors, 'Direct', widget.onLive),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _button(IconData icon, String label, VoidCallback? onPressed) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: TextButton.icon(onPressed: onPressed, icon: Icon(icon), label: Text(label)),
  );
}
