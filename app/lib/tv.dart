import 'package:flutter/services.dart';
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

/// Champs de texte à la télécommande. Sans ceci, Flutter garde les flèches pour le curseur : impossible de quitter un
/// champ, et le clavier s'ouvre sur chaque champ traversé. Ici les flèches changent de champ et OK ouvre le clavier.
class TvKeys extends StatefulWidget {
  const TvKeys({super.key, required this.child});

  final Widget child;

  @override
  State<TvKeys> createState() => _TvKeysState();
}

class _TvKeysState extends State<TvKeys> {
  FocusNode? _lastField;

  static EditableTextState? _editable(FocusNode? node) => node?.context?.findAncestorStateOfType<EditableTextState>();

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_focusChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusChanged);
    super.dispose();
  }

  void _focusChanged() {
    final now = FocusManager.instance.primaryFocus;
    if (_editable(now) != null) {
      _lastField = now;
    } else if (now is! FocusScopeNode) {
      _lastField = null;
    }
  }

  /// Élément choisi, avant même que Flutter n'applique la sélection.
  static FocusNode? _selected() {
    FocusNode? node = FocusManager.instance.rootScope;
    while (node is FocusScopeNode) {
      node = node.focusedChild;
    }
    return node;
  }

  static FocusNode? _fieldAround(FocusNode? button) {
    if (button == null || _editable(button) != null) return null;
    FocusNode? found;
    void visit(Element e) {
      if (e.widget case EditableText(:final focusNode)) found = focusNode;
      if (found == null) e.visitChildren(visit);
    }

    button.context?.visitAncestorElements((e) {
      if (e.widget is! InputDecorator) return true;
      visit(e);
      return false;
    });
    return found;
  }

  void _move(TraversalDirection direction) {
    var from = FocusManager.instance.primaryFocus;
    // « Terminé » sur le clavier retire la sélection : repartir du champ rempli, pas du haut de l'écran.
    if (from is FocusScopeNode && _lastField?.context != null && _lastField!.nearestScope == from) {
      from = _lastField!..requestFocus();
    }
    from?.focusInDirection(direction);
    var to = _selected();
    // Bouton dans un champ (icône à droite) atteint par le haut ou le bas : c'est le champ qu'on vise.
    if (direction == TraversalDirection.up || direction == TraversalDirection.down) {
      final field = _fieldAround(to);
      if (field != null && field != from) to = field..requestFocus();
    }
    // Champ sélectionné sans ouvrir le clavier, ce que ferait aussi Flutter en y plaçant le premier curseur.
    to?.consumeKeyboardToken();
    final text = _editable(to)?.widget.controller;
    if (text != null && !text.selection.isValid) {
      text.selection = TextSelection.collapsed(offset: text.text.length);
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    final field = _editable(FocusManager.instance.primaryFocus);
    if (field == null || event is KeyUpEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.select) {
      field.requestKeyboard();
      return KeyEventResult.handled;
    }
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      _ => null,
    };
    if (direction == null) return KeyEventResult.ignored;
    // Le curseur garde ses flèches tant qu'il peut avancer dans le texte.
    final vertical = direction == TraversalDirection.up || direction == TraversalDirection.down;
    final back = direction == TraversalDirection.up || direction == TraversalDirection.left;
    final caret = field.textEditingValue.selection.extentOffset;
    final edge = caret < 0 || caret == (back ? 0 : field.textEditingValue.text.length);
    if (!edge && !(vertical && field.widget.maxLines == 1)) return KeyEventResult.ignored;
    _move(direction);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Actions(
    actions: {
      DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
        onInvoke: (intent) {
          _move(intent.direction);
          return null;
        },
      ),
    },
    child: Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: widget.child),
  );
}
