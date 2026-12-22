import 'package:material_ui/material_ui.dart';

import 'review.dart' show durationLabel, hourMinute, localTime;
import 'src/rust/api/browse.dart' show labelName;
import 'src/rust/api/core.dart';
import 'timeline.dart';
import 'tv.dart' show isTv;

/// Sous le direct, façon Tender : onglets Événements / Chronologie / Détail et filtres Type, Objets, Zones.
class LiveActivityPanel extends StatefulWidget {
  const LiveActivityPanel({
    super.key,
    required this.server,
    required this.camera,
    required this.from,
    required this.to,
    required this.now,
    required this.onSeek,
    this.onScrub,
    this.onReviews,
  });
  final ServerView server;
  final String camera;
  final double from, to;
  final double? now;
  final void Function(double at) onSeek;
  final void Function(double at)? onScrub;
  final void Function(List<ReviewView> reviews)? onReviews;

  @override
  State<LiveActivityPanel> createState() => _LiveActivityPanelState();
}

/// Review en cours à l'instant [t], la plus récente d'abord.
ReviewView? reviewAt(List<ReviewView> reviews, double t, double to) {
  for (final r in reviews) {
    if (r.startTime <= t && t <= (r.endTime ?? to)) return r;
  }
  return null;
}

String reviewName(ReviewView r) =>
    r.title ?? (r.labels.isEmpty ? 'Activité' : r.labels.map((l) => labelName(label: l)).join(', '));

class _LiveActivityPanelState extends State<LiveActivityPanel> {
  int _tab = isTv ? 0 : 1; // télé : la chronologie est sous la vidéo (TvLiveControls)
  List<ReviewView> _reviews = const [];
  bool? _alerts; // null : alertes et détections
  final _labels = <String>{};
  final _zones = <String>{};

  bool _show(ReviewView r) =>
      (_alerts == null || r.alert == _alerts) &&
      (_labels.isEmpty || r.labels.any(_labels.contains)) &&
      (_zones.isEmpty || r.zones.any(_zones.contains));

  @override
  Widget build(BuildContext context) {
    final timeline = ActivityTimeline(
      server: widget.server,
      camera: widget.camera,
      from: widget.from,
      to: widget.to,
      now: widget.now,
      minutePx: 4,
      scale: 60,
      filter: _show,
      onSeek: widget.onSeek,
      onScrub: widget.onScrub,
      onReviews: (r) {
        setState(() => _reviews = r);
        widget.onReviews?.call(r);
      },
    );
    final shown = _reviews.where(_show).toList();
    return Theme(
      data: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Theme.of(context).colorScheme.primary,
          brightness: Brightness.dark,
        ),
      ),
      // Texte clair sur le fond sombre du direct (le style hérité vient du thème de l'app).
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              // Colonne étroite (paysage) : icônes seules, le nom en info-bulle.
              child: LayoutBuilder(
                builder: (context, box) {
                  final narrow = box.maxWidth < 380;
                  ButtonSegment<int> tab(int v, IconData icon, String name) => ButtonSegment(
                    value: v,
                    tooltip: name,
                    icon: narrow ? Icon(icon) : null,
                    label: narrow ? null : Text(name, maxLines: 1, softWrap: false),
                  );
                  return SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: [
                      tab(0, Icons.view_list_outlined, 'Événements'),
                      if (!isTv) tab(1, Icons.timeline, 'Chronologie'),
                      tab(2, Icons.info_outline, 'Détail'),
                    ],
                    selected: {_tab},
                    onSelectionChanged: (s) => setState(() => _tab = s.first),
                  );
                },
              ),
            ),
            _filters(),
            Expanded(
              // Tous les onglets restent montés : la frise lit les données des deux autres.
              child: IndexedStack(
                index: _tab,
                sizing: StackFit.expand,
                children: [_events(shown), timeline, _detail(shown)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filters() {
    final labels = {for (final r in _reviews) ...r.labels}.toList()..sort();
    final zones = {for (final r in _reviews) ...r.zones}.toList()..sort();
    Widget menu<T>(String name, bool active, List<(T, String, bool)> items, void Function(T) pick) =>
        PopupMenuButton<T>(
          tooltip: 'Filtre $name',
          enabled: items.isNotEmpty,
          onSelected: (v) => setState(() => pick(v)),
          itemBuilder: (_) => [
            for (final (v, text, checked) in items) CheckedPopupMenuItem(value: v, checked: checked, child: Text(text)),
          ],
          child: Chip(
            label: Row(mainAxisSize: MainAxisSize.min, children: [Text(name), const Icon(Icons.arrow_drop_down)]),
            avatar: active ? const Icon(Icons.filter_alt, size: 16) : null,
            visualDensity: VisualDensity.compact,
          ),
        );
    void toggle(Set<String> set, String v) => set.contains(v) ? set.remove(v) : set.add(v);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Row(
        spacing: 8,
        children: [
          // Valeurs non nulles : un menu qui rend null est traité comme annulé (« Toutes » serait sans effet).
          menu<int>('Type', _alerts != null, [
            (0, 'Toutes', _alerts == null),
            (1, 'Alertes', _alerts == true),
            (2, 'Détections', _alerts == false),
          ], (v) => _alerts = v == 0 ? null : v == 1),
          menu<String>('Objets', _labels.isNotEmpty, [
            for (final l in labels) (l, labelName(label: l), _labels.contains(l)),
          ], (v) => toggle(_labels, v)),
          menu<String>('Zones', _zones.isNotEmpty, [
            for (final z in zones) (z, z, _zones.contains(z)),
          ], (v) => toggle(_zones, v)),
        ],
      ),
    );
  }

  Widget _badge(ReviewView r, {double size = 40}) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: r.alert ? Theme.of(context).colorScheme.error : Colors.amber,
      borderRadius: BorderRadius.circular(size / 4),
    ),
    child: Icon(labelIcon(r.labels.firstOrNull ?? ''), color: Colors.black87, size: size * 0.6),
  );

  String _when(ReviewView r) {
    final end = r.endTime;
    return '${hourMinute(localTime(r.startTime))} · ${end == null ? 'en cours' : durationLabel(end - r.startTime)}';
  }

  Widget _events(List<ReviewView> shown) {
    if (shown.isEmpty) return const Center(child: Text('Aucun événement sur la période'));
    return ListView.builder(
      itemCount: shown.length,
      itemBuilder: (context, i) {
        final r = shown[i];
        final thumb = r.thumbUrl;
        final t = widget.now;
        return ListTile(
          autofocus: isTv && i == 0,
          // Événement en cours de lecture en surbrillance.
          selected: t != null && reviewAt([r], t, widget.to) != null,
          leading: SizedBox(
            width: 96,
            height: 54,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: thumb == null
                      ? const ColoredBox(color: Colors.white10)
                      : Image.network(
                          thumb,
                          fit: BoxFit.cover,
                          cacheWidth: 192, // miniature : pas besoin de la pleine résolution en mémoire
                          errorBuilder: (_, _, _) => const ColoredBox(color: Colors.white10),
                        ),
                ),
                Positioned(left: 4, top: 4, child: _badge(r, size: 20)),
              ],
            ),
          ),
          title: Text(reviewName(r)),
          subtitle: Text([_when(r), ...r.zones].join(' · ')),
          trailing: r.alert ? const Text('Alerte') : null,
          onTap: () => widget.onSeek(r.startTime),
        );
      },
    );
  }

  Widget _detail(List<ReviewView> shown) {
    final t = widget.now;
    final r = t == null ? null : reviewAt(shown, t, widget.to);
    if (r == null) {
      // Les plus proches de part et d'autre du curseur (liste du plus récent au plus ancien).
      final before = t == null ? shown.firstOrNull : shown.where((e) => e.startTime < t).firstOrNull;
      final after = t == null ? null : shown.where((e) => e.startTime > t).lastOrNull;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                shown.isEmpty ? 'Aucun événement sur la période.' : 'Aucun événement à cet instant.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (before != null)
                    OutlinedButton.icon(
                      onPressed: () => widget.onSeek(before.startTime),
                      icon: const Icon(Icons.skip_previous),
                      label: Text('Précédent · ${hourMinute(localTime(before.startTime))}'),
                    ),
                  if (after != null)
                    OutlinedButton.icon(
                      onPressed: () => widget.onSeek(after.startTime),
                      icon: const Icon(Icons.skip_next),
                      label: Text('Suivant · ${hourMinute(localTime(after.startTime))}'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    final text = Theme.of(context).textTheme;
    final thumb = r.thumbUrl;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            _badge(r),
            const SizedBox(width: 12),
            Expanded(child: Text(reviewName(r), style: text.titleMedium)),
            Text(r.alert ? 'Alerte' : 'Détection'),
          ],
        ),
        const SizedBox(height: 8),
        Text(_when(r)),
        if (thumb != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.network(thumb, errorBuilder: (_, _, _) => const SizedBox.shrink()),
            ),
          ),
        if (r.labels.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Objets', style: text.labelLarge),
          Text(r.labels.map((l) => labelName(label: l)).join(', ')),
        ],
        if (r.zones.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Zones', style: text.labelLarge),
          Text(r.zones.join(', ')),
        ],
        if (r.summary != null) ...[
          const SizedBox(height: 12),
          Text('Résumé', style: text.labelLarge),
          Text(r.summary!),
        ],
      ],
    );
  }
}
