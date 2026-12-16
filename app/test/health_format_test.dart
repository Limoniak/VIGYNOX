import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/health.dart';

void main() {
  test('durée de fonctionnement', () {
    expect(uptimeLabel(8 * 60 + 5), '8 min');
    expect(uptimeLabel(5 * 3600 + 7 * 60), '5 h 07 min');
    expect(uptimeLabel(3 * 86400 + 4 * 3600 + 59), '3 j 4 h');
  });

  test('tailles', () {
    expect(sizeLabel(512), '512 Mo');
    expect(sizeLabel(1536), '1,5 Go');
    expect(sizeLabel(2.3 * 1024 * 1024), '2,3 To');
  });
}
