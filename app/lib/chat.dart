import 'package:material_ui/material_ui.dart';

import 'servers.dart' show describeError;
import 'src/rust/api/admin.dart';
import 'src/rust/api/core.dart';

/// Chat avec l'IA configurée dans Frigate (genai) : elle consulte caméras et objets suivis.
/// Avant toute action d'écriture, Frigate demande l'accord : l'utilisateur autorise ou refuse.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<(bool user, String text)> _bubbles = [];
  String _chain = ''; // conversation renvoyée par Frigate, rejouée telle quelle
  List<PendingTool> _pending = [];
  bool _busy = false;

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _turn({String? text, List<ToolDecision> decisions = const []}) async {
    setState(() {
      _busy = true;
      if (text != null) _bubbles.add((true, text));
      _pending = [];
    });
    _toBottom();
    try {
      final r = await chat(serverId: widget.server.id, chain: _chain, text: text, decisions: decisions);
      if (!mounted) return;
      setState(() {
        _chain = r.chain;
        _pending = r.pending;
        if (r.text != null) _bubbles.add((false, r.text!));
      });
    } catch (e) {
      if (mounted) setState(() => _bubbles.add((false, '⚠ ${describeError(e)}')));
    } finally {
      if (mounted) setState(() => _busy = false);
      _toBottom();
    }
  }

  void _send() {
    final t = _input.text.trim();
    if (t.isEmpty || _busy || _pending.isNotEmpty) return;
    _input.clear();
    _turn(text: t);
  }

  void _decide(bool approve) => _turn(
    decisions: [for (final p in _pending) ToolDecision(id: p.id, approve: approve)],
  );

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Chat IA'),
        actions: [
          IconButton(
            tooltip: 'Nouvelle conversation',
            icon: const Icon(Icons.add_comment_outlined),
            onPressed: _busy
                ? null
                : () => setState(() {
                    _bubbles.clear();
                    _chain = '';
                    _pending = [];
                  }),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: _bubbles.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: Text(
                          'Posez une question sur vos caméras : « Qui est passé devant la porte ce matin ? »\n'
                          'L\'IA doit être configurée dans Frigate (genai).',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.all(12),
                      children: [
                        for (final (user, text) in _bubbles)
                          Align(
                            alignment: user ? Alignment.centerRight : Alignment.centerLeft,
                            child: Container(
                              constraints: const BoxConstraints(maxWidth: 520),
                              margin: const EdgeInsets.symmetric(vertical: 4),
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: user ? colors.primaryContainer : colors.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: SelectableText(text),
                            ),
                          ),
                        if (_pending.isNotEmpty)
                          Card.outlined(
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('L\'IA veut agir sur Frigate :'),
                                  for (final p in _pending)
                                    ListTile(
                                      contentPadding: EdgeInsets.zero,
                                      leading: const Icon(Icons.build_outlined),
                                      title: Text(p.name.replaceAll('_', ' ')),
                                      subtitle: Text(p.arguments, style: const TextStyle(fontFamily: 'monospace')),
                                    ),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      TextButton(
                                        onPressed: _busy ? null : () => _decide(false),
                                        child: const Text('Refuser'),
                                      ),
                                      FilledButton(
                                        onPressed: _busy ? null : () => _decide(true),
                                        child: const Text('Autoriser'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (_busy) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
                      ],
                    ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 4000,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _send(),
                        decoration: const InputDecoration(hintText: 'Votre question', counterText: ''),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Envoyer',
                      onPressed: _busy || _pending.isNotEmpty ? null : _send,
                      icon: const Icon(Icons.send),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
