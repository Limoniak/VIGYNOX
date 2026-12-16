import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/rules.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';

void main() {
  test('jours', () {
    expect(daysLabel(127), 'tous les jours');
    expect(daysLabel(0x1F), 'lun–ven');
    expect(daysLabel(0x60), 'week-end');
    expect(daysLabel(0x05), 'lun, mer');
  });

  test('résumé d\'une règle', () {
    const all = RuleDto(id: 1, severity: RuleSeverityDto.alert, minScore: 0, daysMask: 127, enabled: true);
    expect(ruleSummary(all, {}), 'Alertes · tous les serveurs · toutes les caméras · tous les jours');
    final r = RuleDto(
      id: 2,
      serverId: 1,
      camera: 'portail',
      labels: ['person'],
      zones: ['allee'],
      severity: RuleSeverityDto.any,
      minScore: 0.7,
      quietFrom: '22:00',
      quietTo: '07:00',
      daysMask: 0x1F,
      enabled: true,
    );
    expect(
      ruleSummary(r, {1: 'Maison'}),
      'Alertes et détections · Maison · portail · person · zones allee · score ≥ 70 % · lun–ven · silence 22:00–07:00',
    );
  });
}
