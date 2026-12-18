import 'package:material_ui/material_ui.dart';

/// Android TV (télécommande, pas d'écran tactile) : vrai au démarrage si l'appareil est une télé.
bool isTv = false;

/// Cadre visible autour d'une carte quand la télécommande (ou un clavier) la sélectionne : l'effet de focus
/// d'un InkWell est peint sous l'image, donc invisible sur une vignette.
class FocusRing extends StatefulWidget {
  const FocusRing({super.key, required this.radius, required this.child});

  final double radius;
  final Widget child;

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (f) => setState(() => _focused = f),
    child: Container(
      foregroundDecoration: _focused
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              border: Border.all(color: Theme.of(context).colorScheme.primary, width: 4),
            )
          : null,
      child: widget.child,
    ),
  );
}
