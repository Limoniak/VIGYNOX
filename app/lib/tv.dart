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
    // Toujours présent : ajouter le cadre à la sélection recréait la carte, qui perdait aussitôt la sélection.
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: _focused
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              border: Border.all(color: Theme.of(context).colorScheme.primary, width: 4),
            )
          : const BoxDecoration(),
      child: widget.child,
    ),
  );
}

/// Champs de texte, curseurs et calendriers à la télécommande. Flutter leur laisse les flèches : impossible d'en
/// sortir, et le clavier s'ouvre sur chaque champ traversé. Ici les flèches passent à l'élément voisin, OK ouvre le
/// clavier ; un curseur garde gauche et droite pour changer sa valeur.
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
    FocusManager.instance.addEarlyKeyEventHandler(_onKey); // avant le curseur ou le champ lui-même
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusChanged);
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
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

  /// Une liste ne construit que ce qui est proche de l'écran : sans voisin déjà construit, la sélection resterait
  /// bloquée ou sauterait hors de la liste. Tant qu'il reste à défiler, avancer dans la liste.
  static bool _scrollInstead(FocusNode from, FocusNode? to, TraversalDirection direction) {
    if (direction != TraversalDirection.up && direction != TraversalDirection.down) return false;
    final context = from.context;
    final list = context == null ? null : Scrollable.maybeOf(context, axis: Axis.vertical);
    if (list == null) return false;
    final inside = to != from && to?.context != null && Scrollable.maybeOf(to!.context!, axis: Axis.vertical) == list;
    final position = list.position;
    final left = direction == TraversalDirection.up ? position.extentBefore : position.extentAfter;
    if (inside || left < 1) return false;
    from.requestFocus();
    final step = left.clamp(0, 200) * (direction == TraversalDirection.up ? -1 : 1);
    position.animateTo(position.pixels + step, duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
    return true;
  }

  void _move(TraversalDirection direction) {
    var from = FocusManager.instance.primaryFocus;
    // « Terminé » sur le clavier retire la sélection : repartir du champ rempli, pas du haut de l'écran.
    if (from is FocusScopeNode && _lastField?.context != null && _lastField!.nearestScope == from) {
      from = _lastField!..requestFocus();
    }
    from?.focusInDirection(direction);
    var to = _selected();
    if (from != null && _scrollInstead(from, to, direction)) return;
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

  KeyEventResult _onKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final now = FocusManager.instance.primaryFocus;
    final field = _editable(now);
    if (field != null && event.logicalKey == LogicalKeyboardKey.select) {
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
    final vertical = direction == TraversalDirection.up || direction == TraversalDirection.down;
    if (field == null) {
      final around = now?.context;
      final trapped =
          (vertical && around?.findAncestorWidgetOfExactType<Slider>() != null) ||
          around?.findAncestorWidgetOfExactType<CalendarDatePicker>() != null;
      if (!trapped) return KeyEventResult.ignored;
      _move(direction);
      return KeyEventResult.handled;
    }
    // Le curseur garde ses flèches tant qu'il peut avancer dans le texte.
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
    child: widget.child,
  );
}
