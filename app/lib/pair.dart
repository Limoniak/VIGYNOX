import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'servers.dart' show describeError, platform, serversChanged;
import 'src/rust/api/core.dart' show ServerView;
import 'src/rust/api/pair.dart';
import 'ui.dart';

/// TV : affiche un QR code à scanner avec VIGYNOX sur le téléphone, qui envoie le serveur (chiffré).
class TvPairScreen extends StatefulWidget {
  const TvPairScreen({super.key});

  @override
  State<TvPairScreen> createState() => _TvPairScreenState();
}

class _TvPairScreenState extends State<TvPairScreen> {
  String? _qr;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    pairCancel();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _qr = null;
      _error = null;
    });
    try {
      final qr = await pairStart();
      if (!mounted) return;
      setState(() => _qr = qr);
      await pairWait();
      serversChanged.value++;
      if (!mounted) return;
      say(context, 'Serveur ajouté depuis le téléphone.');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final qr = _qr;
    return Scaffold(
      appBar: AppBar(title: const Text('Configurer depuis le téléphone')),
      body: SafeArea(
        top: false,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: _error != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(describeError(_error!), textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton(autofocus: true, onPressed: _start, child: const Text('Recommencer')),
                    ],
                  )
                : qr == null
                ? const CircularProgressIndicator()
                : Wrap(
                    spacing: 40,
                    runSpacing: 24,
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                        child: QrImageView(
                          key: ValueKey(qr),
                          data: qr,
                          size: 240,
                          semanticsLabel: 'QR code de configuration',
                        ),
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Sur votre téléphone', style: text.titleLarge),
                            const SizedBox(height: 12),
                            const Text(
                              '1. Ouvrez VIGYNOX › Réglages.\n'
                              '2. Sur le serveur à copier, touchez les trois points, puis « Envoyer vers une télé ».\n'
                              '3. Scannez ce code.\n\n'
                              'Le téléphone et la télé doivent être sur le même réseau. Les identifiants voyagent '
                              'chiffrés ; ce code ne sert qu\'une fois et expire dans 5 minutes.',
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// Téléphone : scanne le QR code de la TV, fait confirmer, puis envoie le serveur.
Future<void> sendServerToTv(BuildContext context, ServerView server) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String m) => messenger.showSnackBar(SnackBar(content: Text(m)));
  final String? qr;
  try {
    qr = await platform.invokeMethod<String>('scanQr');
  } on PlatformException {
    return say('Autorisez l\'appareil photo pour VIGYNOX dans les réglages Android.');
  }
  if (qr == null || !context.mounted) return;
  final String tv;
  try {
    tv = pairCheck(qr: qr);
  } catch (e) {
    return say(describeError(e));
  }
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Envoyer vers la télé ?'),
      content: Text(
        '« ${server.name} », identifiants compris, sera ajouté sur la télé $tv.\n\n'
        'Continuez seulement si ce QR code s\'affiche sur votre télé.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Envoyer')),
      ],
    ),
  );
  if (ok != true) return;
  try {
    await pairSend(serverId: server.id, qr: qr);
    say('« ${server.name} » est configuré sur la télé.');
  } catch (e) {
    say(describeError(e));
  }
}
