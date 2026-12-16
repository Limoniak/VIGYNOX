import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/lock.dart';

void main() {
  test('reverrouille après une minute cachée, seulement si activé', () {
    final t = DateTime(2026, 12, 16, 22);
    expect(shouldLock(enabled: true, hiddenAt: t, now: t.add(const Duration(seconds: 59))), isFalse);
    expect(shouldLock(enabled: true, hiddenAt: t, now: t.add(const Duration(minutes: 1))), isTrue);
    expect(shouldLock(enabled: false, hiddenAt: t, now: t.add(const Duration(hours: 1))), isFalse);
    expect(shouldLock(enabled: true, hiddenAt: null, now: t), isFalse);
  });
}
