import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/false_alarms.dart';
import 'package:frigate_mobile/tv_install.dart';

void main() {
  test('une télé par adresse, avec son vrai nom et ses ports', () {
    final tvs = groupTvs([
      {'host': '192.168.1.20', 'port': 41000, 'type': '_adb-tls-connect._tcp', 'name': 'adb-XYZ-abc'},
      {'host': '192.168.1.20', 'port': 6466, 'type': '_androidtvremote2._tcp', 'name': 'Salon'},
      {'host': '192.168.1.20', 'port': 37123, 'type': '_adb-tls-pairing._tcp', 'name': 'adb-XYZ-abc'},
      {'host': '192.168.1.21', 'port': 6466, 'type': '_androidtvremote2._tcp', 'name': 'Chambre'},
      {'host': '192.168.1.22', 'port': 5555, 'type': '_adb._tcp', 'name': 'adb-1'},
    ]);
    expect(tvs.map((t) => (t.name, t.host, t.port, t.wireless, t.pairingPort)), [
      ('Salon', '192.168.1.20', 41000, true, 37123),
      ('Chambre', '192.168.1.21', null, false, null),
      ('adb-1', '192.168.1.22', 5555, false, null),
    ]);
  });

  test('coût d\'un réglage, dit clairement', () {
    expect(lossLabel(0, 0), contains('Aucune vraie détection'));
    expect(lossLabel(0, 12), 'N\'aurait écarté aucune des 12 vraies détections récentes.');
    expect(lossLabel(0.1, 20), 'Aurait aussi écarté 10 % des 20 vraies détections récentes.');
  });
}
