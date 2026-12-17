import 'package:material_ui/material_ui.dart';

/// Palette de la charte VIGYNOX.
const deepNavy = Color(0xFF101827);
const electricBlue = Color(0xFF3185F5);
const softWhite = Color(0xFFF4F6FA);

bool _dark(BuildContext context) => Theme.of(context).brightness == Brightness.dark;

/// Symbole VIGYNOX, tracé depuis le logo fourni (branding/symbole*.svg) : navy sur fond clair, clair sur fond sombre.
class VigynoxMark extends StatelessWidget {
  const VigynoxMark({super.key, this.size = 64});
  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
    _dark(context) ? 'assets/brand/symbole-clair.png' : 'assets/brand/symbole.png',
    width: size,
    height: size,
    semanticLabel: 'VIGYNOX',
  );
}

/// Logo principal : symbole et nom VIGYNOX (branding/logo*.svg).
class VigynoxLogo extends StatelessWidget {
  const VigynoxLogo({super.key, this.width = 240});
  final double width;

  @override
  Widget build(BuildContext context) => Image.asset(
    _dark(context) ? 'assets/brand/logo-clair.png' : 'assets/brand/logo.png',
    width: width,
    semanticLabel: 'VIGYNOX',
  );
}
