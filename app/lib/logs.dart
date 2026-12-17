import 'package:material_ui/material_ui.dart';

import 'servers.dart' show describeError;
import 'src/rust/api/admin.dart';
import 'src/rust/api/core.dart';

/// Dernières lignes des journaux de Frigate, go2rtc et nginx (administrateurs).
class LogsScreen extends StatefulWidget {
  const LogsScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  static const _lines = 500;
  String _service = 'frigate';
  String _filter = '';
  late Future<LogTail> _logs = _fetch();

  Future<LogTail> _fetch() => serviceLogs(serverId: widget.server.id, service: _service, lines: _lines);

  void _reload() => setState(() {
    _logs = _fetch();
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Journaux'),
        actions: [IconButton(tooltip: 'Actualiser', icon: const Icon(Icons.refresh), onPressed: _reload)],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'frigate', label: Text('Frigate')),
                ButtonSegment(value: 'go2rtc', label: Text('go2rtc')),
                ButtonSegment(value: 'nginx', label: Text('nginx')),
              ],
              selected: {_service},
              onSelectionChanged: (s) {
                _service = s.first;
                _reload();
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Filtrer (ex. error)'),
              onChanged: (v) => setState(() => _filter = v.trim().toLowerCase()),
            ),
          ),
          Expanded(
            child: FutureBuilder(
              future: _logs,
              builder: (context, snap) {
                if (snap.hasError) {
                  return Center(
                    child: Padding(padding: const EdgeInsets.all(24), child: Text(describeError(snap.error!))),
                  );
                }
                final tail = snap.data;
                if (tail == null) return const Center(child: CircularProgressIndicator());
                final lines = _filter.isEmpty
                    ? tail.lines
                    : tail.lines.where((l) => l.toLowerCase().contains(_filter)).toList();
                if (lines.isEmpty) return const Center(child: Text('Aucune ligne.'));
                return Column(
                  children: [
                    if (tail.total > tail.lines.length)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          '${tail.lines.length} dernières lignes sur ${tail.total}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    Expanded(
                      // Le plus récent en bas, visible dès l'ouverture.
                      child: ListView.builder(
                        reverse: true,
                        padding: const EdgeInsets.all(12),
                        itemCount: lines.length,
                        itemBuilder: (context, i) {
                          final line = lines[lines.length - 1 - i];
                          final upper = line.toUpperCase();
                          final color = upper.contains('ERROR') || upper.contains('CRITICAL')
                              ? colors.error
                              : upper.contains('WARN')
                              ? colors.tertiary
                              : colors.onSurface;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: SelectableText(
                              line,
                              style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: color),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
