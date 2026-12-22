import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frigate_mobile/servers.dart';
import 'package:frigate_mobile/tv.dart';
import 'package:material_ui/material_ui.dart';

/// Libellé du champ de texte sélectionné, ou null.
String? field(WidgetTester t) {
  final c = FocusManager.instance.primaryFocus?.context;
  return c?.findAncestorWidgetOfExactType<TextField>()?.decoration?.labelText;
}

void main() {
  for (final size in const [Size(960, 540), Size(1920, 1080)]) {
    testWidgets('télécommande : parcourir et remplir le formulaire serveur, $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          builder: (_, child) => TvKeys(child: child!),
          home: const ServerForm(),
        ),
      );
      Future<void> press(LogicalKeyboardKey key) async {
        await t.sendKeyEvent(key);
        await t.pumpAndSettle();
      }

      const down = LogicalKeyboardKey.arrowDown, up = LogicalKeyboardKey.arrowUp;
      await press(down);
      while (field(t) != 'Nom') {
        await press(down);
      }
      expect(t.testTextInput.isVisible, isFalse, reason: 'champ traversé : pas de clavier');

      await press(LogicalKeyboardKey.select);
      expect(t.testTextInput.isVisible, isTrue, reason: 'OK ouvre le clavier');
      t.testTextInput.enterText('Maison');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await press(down);
      expect(field(t), 'URL locale (facultatif)', reason: 'repart du champ rempli');
      expect(t.testTextInput.isVisible, isFalse);

      // Clavier fermé par Retour : la télécommande reprend la main.
      await press(LogicalKeyboardKey.select);
      t.testTextInput.enterText('https://a');
      await t.pump();
      await press(LogicalKeyboardKey.arrowRight);
      expect(field(t), isNot('URL distante (facultatif)'));
      expect(FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<IconButton>(), isNotNull);
      await press(LogicalKeyboardKey.arrowLeft);
      expect(field(t), 'URL locale (facultatif)');
      await press(LogicalKeyboardKey.arrowLeft);
      expect(field(t), 'URL locale (facultatif)', reason: 'le curseur recule dans le texte');
      await press(down);
      expect(field(t), 'URL distante (facultatif)');
      await press(up);
      expect(field(t), 'URL locale (facultatif)');

      // Tout le formulaire se parcourt, jusqu'au bouton final.
      for (var i = 0; i < 12; i++) {
        await press(down);
      }
      expect(FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<FilledButton>(), isNotNull);
      expect(t.takeException(), isNull);
    });
  }
}
