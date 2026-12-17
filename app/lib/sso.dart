import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'servers.dart' show describeError, platform;
import 'src/rust/api/core.dart';

/// Connexion SSO Pangolin dans une WebView, en secours du jeton d'accès.
/// Dès que la page revient sur l'adresse distante, la session est confiée au core (chiffrée)
/// et effacée de la WebView.
class SsoScreen extends StatefulWidget {
  const SsoScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<SsoScreen> createState() => _SsoScreenState();
}

class _SsoScreenState extends State<SsoScreen> {
  late final Uri _remote = Uri.parse(widget.server.remoteUrl!);
  late final WebViewController _web;
  bool _ready = false;
  bool _captured = false;
  int _progress = 0;

  @override
  void initState() {
    super.initState();
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted) // la page de connexion Pangolin en a besoin
      ..setNavigationDelegate(
        NavigationDelegate(
          // Jamais de page en clair pendant une connexion.
          onNavigationRequest: (r) =>
              r.url.startsWith('https://') ? NavigationDecision.navigate : NavigationDecision.prevent,
          onProgress: (p) => mounted ? setState(() => _progress = p) : null,
          onPageFinished: _onPage,
        ),
      );
    // Partir d'une WebView vide : pas de session d'un autre compte réutilisée.
    platform.invokeMethod('clearWebCookies').then((_) async {
      await _web.loadRequest(_remote);
      if (mounted) setState(() => _ready = true);
    });
  }

  Future<void> _onPage(String url) async {
    final page = Uri.tryParse(url);
    if (_captured || page == null || page.host != _remote.host) return;
    final cookies = await platform.invokeMethod<String>('ssoCookies', _remote.toString());
    if (cookies == null || cookies.trim().isEmpty || _captured) return; // pas encore connecté
    _captured = true;
    try {
      await setSsoCookies(serverId: widget.server.id, cookies: cookies);
      await platform.invokeMethod('clearWebCookies');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Session Pangolin enregistrée.')));
      Navigator.pop(context, true);
    } on CoreError catch (e) {
      _captured = false;
      // Pangolin demande encore la connexion (cookie posé avant le login) : on attend la page suivante.
      if (e.kind == CoreErrorKind.authRequired || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(describeError(e))));
    } catch (e) {
      _captured = false;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }

  @override
  void dispose() {
    if (!_captured) platform.invokeMethod('clearWebCookies');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Connexion · ${widget.server.name}'),
        bottom: _progress < 100
            ? PreferredSize(
                preferredSize: const Size.fromHeight(4),
                child: LinearProgressIndicator(value: _progress == 0 ? null : _progress / 100),
              )
            : null,
      ),
      body: _ready ? WebViewWidget(controller: _web) : const Center(child: CircularProgressIndicator()),
    );
  }
}
