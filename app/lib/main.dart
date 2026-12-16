import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'servers.dart';
import 'src/rust/api/core.dart' as core;
import 'src/rust/frb_generated.dart';

const platform = MethodChannel('frigate/platform');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  // Clé des secrets : gardée par le Keystore Android, jamais écrite en clair.
  final boot = (await platform.invokeMapMethod<String, Object>('bootstrap'))!;
  await core.initCore(
    dbPath: '${boot['dir']}/frigate.db',
    dataKey: boot['dataKey']! as Uint8List,
  );
  platform.setMethodCallHandler((call) async {
    if (call.method == 'networkChanged') core.networkChanged();
  });
  runApp(const FrigateApp());
}

ThemeData _theme(ColorScheme scheme) => ThemeData(
  colorScheme: scheme,
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide.none,
    ),
  ),
  cardTheme: CardThemeData(
    elevation: 0,
    color: scheme.surfaceContainer,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
  ),
  dialogTheme: DialogThemeData(
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
  ),
);

class FrigateApp extends StatelessWidget {
  const FrigateApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Material You : couleurs du fond d'écran, sinon un bleu par défaut.
    return DynamicColorBuilder(
      builder: (light, dark) {
        const seed = Color(0xFF3B6FB6);
        return MaterialApp(
          title: 'Frigate Mobile',
          theme: _theme(light ?? ColorScheme.fromSeed(seedColor: seed)),
          darkTheme: _theme(
            dark ??
                ColorScheme.fromSeed(
                  seedColor: seed,
                  brightness: Brightness.dark,
                ),
          ),
          home: const Shell(),
        );
      },
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: const [
          _Placeholder(icon: Icons.videocam_outlined, text: 'Live : écran suivant'),
          _Placeholder(icon: Icons.history, text: 'Review : à venir'),
          ServersScreen(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.videocam_outlined), selectedIcon: Icon(Icons.videocam), label: 'Live'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Review'),
          NavigationDestination(icon: Icon(Icons.dns_outlined), selectedIcon: Icon(Icons.dns), label: 'Serveurs'),
        ],
      ),
    );
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 12),
          Text(text, style: Theme.of(context).textTheme.bodyLarge),
        ],
      ),
    ),
  );
}
