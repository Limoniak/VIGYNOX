import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'review.dart' show decimal;
import 'servers.dart' show camLabel, describeError;
import 'src/rust/api/browse.dart';
import 'src/rust/api/core.dart';

/// Comptes tirés des reviews d'une période : par jour, par heure de la semaine, par caméra, par objet.
class ReviewStats {
  ReviewStats.from(List<ReviewView> reviews, DateTime now, this.days) {
    final today = DateTime(now.year, now.month, now.day);
    final first = DateTime(today.year, today.month, today.day - days + 1);
    alertsPerDay = List.filled(days, 0);
    detectionsPerDay = List.filled(days, 0);
    for (final r in reviews) {
      final t = DateTime.fromMillisecondsSinceEpoch((r.startTime * 1000).round());
      // Jour calendaire (et non tranches de 24 h) : juste aux changements d'heure.
      final d = DateTime(t.year, t.month, t.day).difference(first).inHours ~/ 24;
      if (d < 0 || d >= days) continue;
      (r.alert ? alertsPerDay : detectionsPerDay)[d]++;
      heat[t.weekday - 1][t.hour]++;
      cameras[r.camera] = (cameras[r.camera] ?? 0) + 1;
      for (final l in r.labels.toSet()) {
        labels[l] = (labels[l] ?? 0) + 1;
      }
    }
  }

  final int days;
  late final List<int> alertsPerDay;
  late final List<int> detectionsPerDay;

  /// [jour de la semaine, lundi = 0][heure].
  final heat = List.generate(7, (_) => List.filled(24, 0));
  final cameras = <String, int>{};
  final labels = <String, int>{};

  int get alerts => alertsPerDay.fold(0, (a, b) => a + b);
  int get detections => detectionsPerDay.fold(0, (a, b) => a + b);
}

/// Activité des 7 ou 30 derniers jours, calculée sur le téléphone à partir des reviews de Frigate.
class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  int _days = 7;
  late Future<ReviewStats> _stats = _load();

  Future<ReviewStats> _load() async {
    final now = DateTime.now();
    final after = DateTime(now.year, now.month, now.day - _days + 1).millisecondsSinceEpoch / 1000;
    final all = <ReviewView>[];
    for (final severity in SeverityDto.values) {
      double? before;
      // shortcut: 5000 reviews par type au plus, au-delà la période est tronquée ; paginer côté serveur si ça arrive.
      for (var n = 0; n < 25; n++) {
        final page = await listReviews(
          serverId: widget.server.id,
          severity: severity,
          unreviewed: false,
          after: after,
          before: before,
          limit: 200,
        );
        all.addAll(page);
        if (page.length < 200) break;
        before = page.last.startTime;
      }
    }
    return ReviewStats.from(all, now, _days);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Statistiques'),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(56),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 7, label: Text('7 jours')),
                ButtonSegment(value: 30, label: Text('30 jours')),
              ],
              selected: {_days},
              onSelectionChanged: (s) => setState(() {
                _days = s.first;
                _stats = _load();
              }),
            ),
          ),
        ),
      ),
    ),
    body: FutureBuilder(
      future: _stats,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(describeError(snap.error!)),
                const SizedBox(height: 12),
                FilledButton.tonal(onPressed: () => setState(() => _stats = _load()), child: const Text('Réessayer')),
              ],
            ),
          );
        }
        final s = snap.data;
        if (s == null || snap.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        return RefreshIndicator(
          onRefresh: () async {
            setState(() => _stats = _load());
            await _stats;
          },
          child: ListView(
            // Tablette : colonne de lecture centrée plutôt que des barres sur toute la largeur.
            padding: EdgeInsets.symmetric(
              vertical: 16,
              horizontal: math.max(16, (MediaQuery.sizeOf(context).width - 720) / 2),
            ),
            children: [
              _totals(s),
              _card('Par jour', _perDay(s)),
              _card('Heures les plus actives', _heatmap(s)),
              _card('Caméras', _ranking(s.cameras, camLabel)),
              _card('Objets', _ranking(s.labels, (l) => labelName(label: l))),
            ],
          ),
        );
      },
    ),
  );

  Widget _card(String title, Widget child) => Card(
    margin: const EdgeInsets.only(top: 12),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          child,
        ],
      ),
    ),
  );

  Widget _totals(ReviewStats s) {
    final text = Theme.of(context).textTheme;
    Widget tile(String value, String label, Color? color) => Expanded(
      child: Column(
        children: [
          Text(value, style: text.headlineMedium?.copyWith(color: color)),
          Text(label, style: text.bodySmall, textAlign: TextAlign.center),
        ],
      ),
    );
    return Row(
      children: [
        tile('${s.alerts}', 'alertes', Colors.redAccent),
        tile('${s.detections}', 'détections', Colors.orange),
        tile(decimal((s.alerts + s.detections) / s.days), 'par jour en moyenne', null),
      ],
    );
  }

  /// Barres empilées : alertes en rouge, détections en orange ; aujourd'hui à droite.
  Widget _perDay(ReviewStats s) {
    final top = [for (var i = 0; i < s.days; i++) s.alertsPerDay[i] + s.detectionsPerDay[i]]
        .fold(1, (a, b) => a > b ? a : b);
    final now = DateTime.now();
    const days = ['L', 'M', 'M', 'J', 'V', 'S', 'D'];
    return Column(
      children: [
        SizedBox(
          height: 120,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < s.days; i++)
                Expanded(
                  child: Tooltip(
                    message: '${s.alertsPerDay[i]} alertes, ${s.detectionsPerDay[i]} détections',
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: s.days > 7 ? 1 : 6),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Container(height: 120 * s.detectionsPerDay[i] / top, color: Colors.orange),
                          Container(height: 120 * s.alertsPerDay[i] / top, color: Colors.redAccent),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            for (var i = 0; i < s.days; i++)
              Expanded(
                child: Text(
                  s.days > 7
                      ? (i % 7 == (s.days - 1) % 7
                            ? '${DateTime(now.year, now.month, now.day - s.days + 1 + i).day}'
                            : '')
                      : days[DateTime(now.year, now.month, now.day - s.days + 1 + i).weekday - 1],
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// Jours de la semaine × heures : plus la case est foncée, plus il y a eu d'événements.
  Widget _heatmap(ReviewStats s) {
    final colors = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.labelSmall;
    final top = s.heat.expand((r) => r).fold(1, (a, b) => a > b ? a : b);
    const names = ['lun', 'mar', 'mer', 'jeu', 'ven', 'sam', 'dim'];
    return Column(
      children: [
        for (var d = 0; d < 7; d++)
          Row(
            children: [
              SizedBox(width: 32, child: Text(names[d], style: small)),
              for (var h = 0; h < 24; h++)
                Expanded(
                  child: Tooltip(
                    message: '${names[d]} ${h}h : ${s.heat[d][h]}',
                    child: Container(
                      height: 14,
                      margin: const EdgeInsets.all(1),
                      color: s.heat[d][h] == 0
                          ? colors.surfaceContainerHighest
                          : Color.lerp(colors.primaryContainer, colors.primary, s.heat[d][h] / top),
                    ),
                  ),
                ),
            ],
          ),
        Row(
          children: [
            const SizedBox(width: 32),
            for (var h = 0; h < 24; h++)
              Expanded(
                child: Text(h % 6 == 0 ? '${h}h' : '', style: small, softWrap: false, overflow: TextOverflow.visible),
              ),
          ],
        ),
      ],
    );
  }

  Widget _ranking(Map<String, int> counts, String Function(String) name) {
    if (counts.isEmpty) return const Text('Rien sur la période.');
    final sorted = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final top = sorted.first.value;
    return Column(
      children: [
        for (final e in sorted.take(10))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                SizedBox(width: 120, child: Text(name(e.key), overflow: TextOverflow.ellipsis)),
                Expanded(child: LinearProgressIndicator(value: e.value / top, minHeight: 8)),
                SizedBox(width: 48, child: Text('${e.value}', textAlign: TextAlign.end)),
              ],
            ),
          ),
      ],
    );
  }
}
