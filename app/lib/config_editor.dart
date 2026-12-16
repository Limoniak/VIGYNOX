import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'servers.dart' show describeError;
import 'src/rust/api/admin.dart';
import 'src/rust/api/core.dart';

/// Éditeur du fichier de configuration YAML de Frigate (administrateurs).
/// Frigate valide le fichier avant de l'écrire et renvoie la ligne fautive.
/// Le texte reste en mémoire : il peut contenir des mots de passe de caméras.
class ConfigEditorScreen extends StatefulWidget {
  const ConfigEditorScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<ConfigEditorScreen> createState() => _ConfigEditorScreenState();
}

class _ConfigEditorScreenState extends State<ConfigEditorScreen> {
  final _text = TextEditingController();
  String? _saved; // dernier texte lu ou enregistré
  Object? _error;
  bool _busy = false;

  bool get _dirty => _saved != null && _text.text != _saved;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final yaml = await configRaw(serverId: widget.server.id);
      if (!mounted) return;
      _saved = yaml;
      _text.text = yaml;
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _save(bool restart) async {
    if (restart &&
        !await confirmAction(
          context,
          'Enregistrer et redémarrer ?',
          'Frigate redémarre (environ une minute) : caméras et enregistrements s\'arrêtent pendant ce temps.',
          action: 'Redémarrer',
        )) {
      return;
    }
    setState(() => _busy = true);
    final yaml = _text.text;
    try {
      await saveConfig(serverId: widget.server.id, yaml: yaml, restart: restart);
      _saved = yaml;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(restart ? 'Enregistré, redémarrage demandé' : 'Enregistré : effet au prochain redémarrage'),
          ),
        );
      }
    } catch (e) {
      // Message de Frigate souvent sur plusieurs lignes (« Line 12: cameras -> … »).
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Configuration refusée'),
            content: SingleChildScrollView(child: SelectableText(describeError(e))),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await confirmAction(
              context,
              'Quitter sans enregistrer ?',
              'Vos modifications seront perdues.',
              action: 'Quitter',
            ) &&
            mounted) {
          Navigator.of(this.context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_dirty ? 'Configuration •' : 'Configuration'),
          actions: [
            IconButton(
              tooltip: 'Annuler les modifications',
              icon: const Icon(Icons.undo),
              onPressed: _dirty && !_busy ? () => _text.text = _saved! : null,
            ),
            IconButton(
              tooltip: 'Enregistrer',
              icon: const Icon(Icons.save_outlined),
              onPressed: _dirty && !_busy ? () => _save(false) : null,
            ),
            IconButton(
              tooltip: 'Enregistrer et redémarrer',
              icon: const Icon(Icons.restart_alt),
              onPressed: _saved != null && !_busy ? () => _save(true) : null,
            ),
          ],
          bottom: _busy
              ? const PreferredSize(preferredSize: Size.fromHeight(4), child: LinearProgressIndicator())
              : null,
        ),
        body: _error != null
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(describeError(_error!)),
                    const SizedBox(height: 12),
                    FilledButton.tonal(onPressed: _load, child: const Text('Réessayer')),
                  ],
                ),
              )
            : _saved == null
            ? const Center(child: CircularProgressIndicator())
            : TextField(
                controller: _text,
                expands: true,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                autocorrect: false,
                enableSuggestions: false,
                textAlignVertical: TextAlignVertical.top,
                style: TextStyle(fontFamily: 'monospace', fontSize: 13, color: colors.onSurface),
                decoration: const InputDecoration(border: InputBorder.none, contentPadding: EdgeInsets.all(12)),
              ),
      ),
    );
  }
}
