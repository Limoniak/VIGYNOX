import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/live.dart' show wallColumns;
import 'package:frigate_mobile/src/rust/api/core.dart';
import 'package:frigate_mobile/stats.dart';
import 'package:material_ui/material_ui.dart' show Size;

ReviewView _r(DateTime t, {bool alert = true, String camera = 'entree', List<String> labels = const ['person']}) =>
    ReviewView(
      id: '$t',
      camera: camera,
      startTime: t.millisecondsSinceEpoch / 1000,
      alert: alert,
      labels: labels,
      zones: const [],
      detections: const [],
      reviewed: false,
    );

void main() {
  test('Statistiques : jours, heures, caméras, objets', () {
    final now = DateTime(2026, 12, 17, 15); // jeudi
    final s = ReviewStats.from(
      [
        _r(DateTime(2026, 12, 17, 9)),
        _r(DateTime(2026, 12, 17, 9, 30), alert: false, camera: 'jardin', labels: ['car', 'car']),
        _r(DateTime(2026, 12, 11, 0, 5)), // premier jour de la période (7 jours)
        _r(DateTime(2026, 12, 10, 23, 59)), // hors période
      ],
      now,
      7,
    );
    expect(s.alertsPerDay, [1, 0, 0, 0, 0, 0, 1]);
    expect(s.detectionsPerDay, [0, 0, 0, 0, 0, 0, 1]);
    expect(s.alerts, 2);
    expect(s.detections, 1);
    expect(s.heat[3][9], 2); // jeudi 9 h
    expect(s.heat[4][0], 1); // vendredi 0 h
    expect(s.cameras, {'entree': 2, 'jardin': 1});
    expect(s.labels, {'person': 2, 'car': 1}); // un objet compte une fois par review
  });

  test('Écran mural : colonnes qui donnent les plus grandes vignettes', () {
    expect(wallColumns(1, const Size(1280, 800)), 1);
    expect(wallColumns(4, const Size(1280, 800)), 2);
    expect(wallColumns(3, const Size(400, 900)), 1); // téléphone en portrait : une colonne
    expect(wallColumns(9, const Size(1280, 720)), 3);
  });
}
