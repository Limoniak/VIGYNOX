import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/motion.dart';
import 'package:frigate_mobile/player.dart';

void main() {
  test('le mouvement est lu dans le pas qui contient l\'instant', () {
    final t = MotionTrack()
      ..times.addAll([100, 130, 190])
      ..levels.addAll([10, 0, 80]);
    expect(t.at(99, 30), 0); // avant le premier pas
    expect(t.at(100, 30), 10);
    expect(t.at(129.9, 30), 10);
    expect(t.at(150, 30), 0); // pas sans mouvement
    expect(t.at(165, 30), 0); // trou : aucun pas entre 160 et 190
    expect(t.at(200, 30), 80);
    expect(t.at(220, 30), 0); // après le dernier pas
    expect(MotionTrack().at(5, 30), 0);
  });

  test('durées et heures du lecteur', () {
    expect(clockLabel(const Duration(seconds: 187)), '03:07');
    expect(clockLabel(const Duration(hours: 1, seconds: 7)), '1:00:07');
    expect(wallClock(DateTime(2026, 12, 16, 9, 5, 3)), '09:05:03');
  });
}
