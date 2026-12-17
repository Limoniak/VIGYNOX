import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/rules.dart';

void main() {
  test('jours', () {
    expect(daysLabel(127), 'tous les jours');
    expect(daysLabel(0x1F), 'lun–ven');
    expect(daysLabel(0x60), 'week-end');
    expect(daysLabel(0x05), 'lun, mer');
  });
}
