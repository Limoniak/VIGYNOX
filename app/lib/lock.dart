import 'package:material_ui/material_ui.dart';

import 'brand.dart';

import 'servers.dart' show platform;

/// Verrou de l'application activé (réglage Android, lu au démarrage).
final lockEnabled = ValueNotifier<bool>(false);

/// Image dans l'image en cours : l'app est en arrière-plan mais visible, pas de verrou.
final pipMode = ValueNotifier<bool>(false);

/// Délai en arrière-plan avant de redemander l'empreinte ou le code.
const lockAfter = Duration(minutes: 1);

/// Reverrouille si l'app est restée cachée plus de [lockAfter].
bool shouldLock({required bool enabled, DateTime? hiddenAt, required DateTime now}) =>
    enabled && hiddenAt != null && now.difference(hiddenAt) >= lockAfter;

/// Couvre l'application tant que l'utilisateur ne s'est pas identifié (empreinte, visage ou code
/// du téléphone). L'état de l'app en dessous est gardé.
class LockGate extends StatefulWidget {
  const LockGate({super.key, required this.child});
  final Widget child;

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> {
  late bool _locked = lockEnabled.value;
  bool _asking = false;
  DateTime? _hiddenAt;
  late final AppLifecycleListener _life = AppLifecycleListener(
    onHide: () {
      if (!pipMode.value) _hiddenAt = DateTime.now();
    },
    onShow: () {
      if (shouldLock(enabled: lockEnabled.value, hiddenAt: _hiddenAt, now: DateTime.now())) {
        setState(() => _locked = true);
        _unlock();
      }
      _hiddenAt = null;
    },
  );

  @override
  void initState() {
    super.initState();
    _life;
    lockEnabled.addListener(_changed);
    pipMode.addListener(_pipChanged);
    if (_locked) WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
  }

  @override
  void dispose() {
    _life.dispose();
    lockEnabled.removeListener(_changed);
    pipMode.removeListener(_pipChanged);
    super.dispose();
  }

  // Verrou désactivé dans les réglages : rien à cacher.
  void _changed() {
    if (!lockEnabled.value && _locked) setState(() => _locked = false);
  }

  // Petite fenêtre fermée : l'app passe en arrière-plan, le délai du verrou part de là.
  void _pipChanged() {
    if (!pipMode.value && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _hiddenAt ??= DateTime.now();
    }
  }

  Future<void> _unlock() async {
    if (_asking) return;
    _asking = true;
    try {
      final ok = await platform.invokeMethod<bool>('authenticate') ?? false;
      if (ok && mounted) setState(() => _locked = false);
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // Verrouillée : l'app reste en mémoire mais n'est ni visible, ni touchable, ni lue par TalkBack.
        ExcludeSemantics(
          excluding: _locked,
          child: AbsorbPointer(absorbing: _locked, child: widget.child),
        ),
        if (_locked)
          Positioned.fill(
            child: Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const VigynoxMark(size: 64),
                    const SizedBox(height: 16),
                    const Text('VIGYNOX est verrouillée'),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: _unlock,
                      icon: const Icon(Icons.fingerprint),
                      label: const Text('Déverrouiller'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
