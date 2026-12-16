import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/review.dart';

void main() {
  final now = DateTime(2026, 12, 16, 10);

  test('libellés de jour', () {
    expect(dayLabel(DateTime(2026, 12, 16, 0, 1), now), 'Aujourd\'hui');
    expect(dayLabel(DateTime(2026, 12, 15, 23, 59), now), 'Hier');
    expect(dayLabel(DateTime(2026, 12, 14, 8), now), 'lundi 14 déc.');
    expect(dayLabel(DateTime(2025, 1, 2, 8), now), 'jeudi 2 janv. 2025');
  });

  test('durées', () {
    expect(durationLabel(44.6), '45 s');
    expect(durationLabel(185), '3 min 05');
    expect(durationLabel(3720), '1 h 02');
  });
}
