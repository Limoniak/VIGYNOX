import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/settings.dart';
import 'package:frigate_mobile/src/rust/api/core.dart';

void main() {
  final at = DateTime(2026, 12, 16, 14, 32).millisecondsSinceEpoch / 1000;

  test('états de la surveillance', () {
    WatchStatusView st(WatchStateDto s, [String? e]) => WatchStatusView(serverId: 1, state: s, error: e, since: at);
    expect(watchLabel(st(WatchStateDto.connected)), 'connecté depuis 14:32');
    expect(watchLabel(st(WatchStateDto.failed, 'serveur injoignable')), 'serveur injoignable (14:32), nouvel essai automatique');
    expect(watchLabel(st(WatchStateDto.authRequired)), 'reconnexion Pangolin requise');
  });
}
