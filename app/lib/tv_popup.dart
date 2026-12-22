import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'rules.dart' show showSimulation;
import 'servers.dart' show platform, rememberLabels, savePref, uiPrefs;
import 'settings.dart' show showAdbHelp;
import 'src/rust/api/core.dart';
import 'ui.dart';

/// Réglages de la fenêtre d'alerte (préférence `popup`, lue par TvPopup.kt : mêmes clés, mêmes défauts).
Map<String, Object?> popupPrefs() {
  final saved = uiPrefs['popup'];
  return {
    'on': true, 'cams': null, 'size': 35, 'pos': 'tr', 'secs': 12, 'media': 'live', 'text': true, //
    'sound': false, 'opacity': 100, 'wake': false, 'remote': false, 'urgent': null,
    if (saved != null) ...jsonDecode(saved) as Map<String, Object?>,
  };
}

/// Android TV : fenêtre d'alerte par-dessus ce que l'on regarde.
class TvPopupScreen extends StatefulWidget {
  const TvPopupScreen({super.key});

  @override
  State<TvPopupScreen> createState() => _TvPopupScreenState();
}

class _TvPopupScreenState extends State<TvPopupScreen> {
  final _prefs = popupPrefs();
  bool _allowed = true;
  bool _editUrgent = false; // réglages affichés : ceux des alertes urgentes
  List<ServerView> _servers = [];

  /// `<serveur>/<caméra>` → nom affiché.
  Map<String, String> _cameras = {};
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _readPermission); // retour des réglages Android
    _readPermission();
    _loadCameras();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _readPermission() async {
    final ok = await platform.invokeMethod<bool>('overlayAllowed') ?? false;
    if (mounted) setState(() => _allowed = ok);
  }

  Future<void> _askPermission() async {
    if (await platform.invokeMethod<bool>('requestOverlay') ?? false) return;
    if (mounted) showAdbHelp(context, 'SYSTEM_ALERT_WINDOW');
  }

  Future<void> _loadCameras() async {
    final servers = (await listServers()).where((s) => s.active).toList();
    final cameras = <String, String>{};
    for (final s in servers) {
      try {
        for (final c in rememberLabels(await listCameras(serverId: s.id))) {
          cameras['${s.id}/${c.name}'] = servers.length > 1 ? '${c.label} (${s.name})' : c.label;
        }
      } catch (_) {} // serveur injoignable : ses caméras gardent leur réglage
    }
    if (mounted) {
      setState(() {
        _servers = servers;
        _cameras = cameras;
      });
    }
  }

  void _set(String key, Object? value) {
    setState(() => _prefs[key] = value);
    savePref('popup', jsonEncode(_prefs));
  }

  Map<String, Object?>? get _urgent => _prefs['urgent'] as Map<String, Object?>?;

  /// Réglage de la fenêtre affichée à l'écran ; une urgence suit les autres alertes tant qu'on ne change rien.
  T _look<T>(String key) => ((_editUrgent ? _urgent![key] : null) ?? _prefs[key]) as T;

  void _setLook(String key, Object value) => _editUrgent ? _set('urgent', {..._urgent!, key: value}) : _set(key, value);

  void _toggleUrgent(bool on) {
    _editUrgent = on;
    _set('urgent', on ? {'size': 60, 'pos': 'cc', 'secs': 30, 'sound': true} : null);
  }

  void _toggleCamera(String id, bool on) {
    // null = toutes, y compris les caméras ajoutées plus tard.
    final now = (_prefs['cams'] as List?)?.cast<String>().toSet() ?? _cameras.keys.toSet();
    on ? now.add(id) : now.remove(id);
    _set('cams', now.containsAll(_cameras.keys) ? null : now.toList());
  }

  void _preview() {
    final chosen = (_prefs['cams'] as List?)?.cast<String>();
    final id = chosen?.where(_cameras.containsKey).firstOrNull ?? _cameras.keys.firstOrNull;
    if (id == null) return say(context, 'Aucune caméra joignable pour l\'aperçu.');
    final slash = id.indexOf('/');
    final camera = id.substring(slash + 1);
    platform.invokeMethod('previewPopup', {
      'json': jsonEncode({
        'server': int.parse(id.substring(0, slash)),
        'camera': camera,
        'title': '${_cameras[id]} : personne',
        'body': 'Aperçu de la fenêtre',
        'link': 'frigate://live/$id',
        'urgent': _editUrgent,
      }),
    });
  }

  @override
  Widget build(BuildContext context) {
    final on = _prefs['on'] == true && _allowed;
    final cams = (_prefs['cams'] as List?)?.cast<String>();
    return Scaffold(
      appBar: AppBar(title: const Text('Fenêtres d\'alerte')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: pagePadding,
          children: [
            if (!_allowed)
              Notice(
                'Autorisez VIGYNOX à s\'afficher par-dessus les autres apps : sans cela, aucune fenêtre n\'apparaît.',
                icon: Icons.warning_amber,
                error: true,
                action: FilledButton(autofocus: true, onPressed: _askPermission, child: const Text('Autoriser')),
              ),
            SettingsCard(
              children: [
                SwitchListTile(
                  autofocus: _allowed,
                  secondary: const Icon(Icons.picture_in_picture_alt_outlined),
                  title: const Text('Afficher une fenêtre à chaque alerte'),
                  subtitle: const Text(
                    'Par-dessus ce que vous regardez, sans l\'interrompre. Vos règles s\'appliquent.',
                  ),
                  value: on,
                  onChanged: _allowed ? (v) => _set('on', v) : null,
                ),
              ],
            ),
            if (on) ...[
              SettingsCard(
                children: [
                  ListTile(
                    leading: const Icon(Icons.play_circle_outline),
                    title: const Text('Voir la fenêtre maintenant'),
                    subtitle: const Text('Avec les réglages ci-dessous'),
                    onTap: _preview,
                  ),
                  ListTile(
                    leading: const Icon(Icons.notification_add_outlined),
                    title: const Text('Simuler une vraie alerte'),
                    subtitle: const Text('Passe par vos règles et le choix des caméras'),
                    onTap: _servers.isEmpty ? null : () => showSimulation(context, _servers),
                  ),
                ],
              ),
              const SectionTitle('Alertes urgentes'),
              SettingsCard(
                children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.priority_high),
                    title: const Text('Une autre fenêtre pour les urgences'),
                    subtitle: const Text('Pour les règles dont la présentation est « Urgente ».'),
                    value: _urgent != null,
                    onChanged: _toggleUrgent,
                  ),
                  if (_urgent != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: FitText('Régler les normales')),
                          ButtonSegment(value: true, label: FitText('Régler les urgentes')),
                        ],
                        selected: {_editUrgent},
                        onSelectionChanged: (v) => setState(() => _editUrgent = v.first),
                      ),
                    ),
                ],
              ),
              const SectionTitle('Position et taille'),
              _PositionPicker(
                pos: _look<String>('pos'),
                size: _look<int>('size'),
                onChanged: (p) => _setLook('pos', p),
              ),
              const SizedBox(height: 12),
              SettingsCard(
                children: [
                  StepTile(
                    icon: Icons.aspect_ratio,
                    title: 'Taille',
                    value: _look<int>('size'),
                    min: 15,
                    max: 100,
                    step: 5,
                    unit: '% de l\'écran',
                    onChanged: (v) => _setLook('size', v),
                  ),
                  StepTile(
                    icon: Icons.timer_outlined,
                    title: 'Durée',
                    value: _look<int>('secs'),
                    min: 3,
                    max: 120,
                    step: _look<int>('secs') < 15 ? 1 : 5,
                    unit: 'secondes',
                    onChanged: (v) => _setLook('secs', v),
                  ),
                  StepTile(
                    icon: Icons.opacity,
                    title: 'Opacité',
                    value: _look<int>('opacity'),
                    min: 20,
                    max: 100,
                    step: 10,
                    unit: '%',
                    onChanged: (v) => _setLook('opacity', v),
                  ),
                ],
              ),
              const SectionTitle('Contenu'),
              SettingsCard(
                children: [
                  ChoiceTile(
                    icon: Icons.videocam_outlined,
                    title: 'Image',
                    value: _look<String>('media'),
                    choices: const {'live': 'Vidéo en direct', 'photo': 'Image fixe', 'none': 'Texte seul'},
                    onChanged: (v) => _setLook('media', v),
                  ),
                  if (_look<String>('media') != 'none')
                    SwitchListTile(
                      secondary: const Icon(Icons.title),
                      title: const Text('Afficher le texte'),
                      value: _look<bool>('text'),
                      onChanged: (v) => _setLook('text', v),
                    ),
                  SwitchListTile(
                    secondary: const Icon(Icons.volume_up_outlined),
                    title: const Text('Émettre un bip'),
                    value: _look<bool>('sound'),
                    onChanged: (v) => _setLook('sound', v),
                  ),
                ],
              ),
              const SectionTitle('Comportement'),
              SettingsCard(
                children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.settings_remote_outlined),
                    title: const Text('Boutons à la télécommande'),
                    subtitle: const Text(
                      'Caméra, Revoir, Silence 30 min ; Retour ferme. Pendant la fenêtre, la télécommande ne pilote plus '
                      'l\'app que vous regardez.',
                    ),
                    value: _prefs['remote']! as bool,
                    onChanged: (v) => _set('remote', v),
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.power_settings_new),
                    title: const Text('Allumer la télé si elle est en veille'),
                    subtitle: const Text('Selon les modèles : l\'écran s\'allume, ou seulement le boîtier.'),
                    value: _look<bool>('wake'),
                    onChanged: (v) => _setLook('wake', v),
                  ),
                ],
              ),
              const SectionTitle('Caméras'),
              SettingsCard(
                children: [
                  if (_cameras.isEmpty) const ListTile(title: Text('Liste indisponible : serveur injoignable.')),
                  for (final MapEntry(key: id, value: label) in _cameras.entries)
                    CheckboxListTile(
                      title: Text(label),
                      value: cams == null || cams.contains(id),
                      onChanged: (v) => _toggleCamera(id, v!),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Télé en miniature : la fenêtre à sa vraie taille relative, et neuf places à choisir.
class _PositionPicker extends StatelessWidget {
  const _PositionPicker({required this.pos, required this.size, required this.onChanged});
  final String pos;
  final int size;
  final ValueChanged<String> onChanged;

  static const _rows = {'t': 'En haut', 'c': 'Au milieu', 'b': 'En bas'};
  static const _cols = {'l': 'à gauche', 'c': 'au centre', 'r': 'à droite'};

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    double at(String c) => const {'t': -1.0, 'l': -1.0, 'c': 0.0, 'b': 1.0, 'r': 1.0}[c]!;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colors.outline, width: 2),
            ),
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: AnimatedAlign(
                    duration: const Duration(milliseconds: 200),
                    alignment: Alignment(at(pos[1]), at(pos[0])),
                    child: FractionallySizedBox(
                      widthFactor: size / 100,
                      heightFactor: size / 100,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: colors.primary, borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                ),
                Column(
                  children: [
                    for (final r in _rows.entries)
                      Expanded(
                        child: Row(
                          children: [
                            for (final c in _cols.entries)
                              Expanded(
                                child: Semantics(
                                  button: true,
                                  selected: pos == r.key + c.key,
                                  label: '${r.value} ${c.value}',
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(16),
                                      focusColor: colors.primary.withValues(alpha: 0.35),
                                      onTap: () => onChanged(r.key + c.key),
                                      child: const SizedBox.expand(),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
