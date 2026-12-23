import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64;
import 'package:material_ui/material_ui.dart';

import 'actions.dart' show pickAction;
import 'servers.dart' show camLabel, platform, rememberLabels, savePref, uiPrefs;
import 'src/rust/api/alerts.dart';
import 'src/rust/api/browse.dart' show labelName;
import 'src/rust/api/core.dart';
import 'tv.dart';
import 'tv_popup.dart' show TvPopupScreen;
import 'ui.dart';

const _dayShort = ['lun', 'mar', 'mer', 'jeu', 'ven', 'sam', 'dim'];
const _dayLetter = ['L', 'M', 'M', 'J', 'V', 'S', 'D'];
const _allDays = 127;
const _allModes = 7;

/// Modes, dans l'ordre du core : 0 maison, 1 absent, 2 nuit.
const alertModes = [
  ('Maison', Icons.home_outlined),
  ('Absent', Icons.directions_walk),
  ('Nuit', Icons.bedtime_outlined),
];

String daysLabel(int mask) => switch (mask) {
  _allDays => 'tous les jours',
  0x1F => 'lun–ven',
  0x60 => 'week-end',
  _ => [
    for (var i = 0; i < 7; i++)
      if (mask & (1 << i) != 0) _dayShort[i],
  ].join(', '),
};

String modesLabel(int mask) => [
  for (final (i, m) in alertModes.indexed)
    if (mask & (1 << i) != 0) m.$1,
].join(' et ');

TimeOfDay? parseHour(String? hhmm) {
  final p = hhmm?.split(':');
  return p == null ? null : TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
}

String formatHour(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// « De 22:00 » et « À 07:00 », chacun ouvrant le choix de l'heure.
class HourRange extends StatelessWidget {
  const HourRange({super.key, required this.from, required this.to, required this.onChanged});
  final TimeOfDay from, to;
  final void Function(TimeOfDay from, TimeOfDay to) onChanged;

  @override
  Widget build(BuildContext context) {
    Widget button(String label, TimeOfDay time, void Function(TimeOfDay) set) => Expanded(
      child: OutlinedButton(
        onPressed: () async {
          final t = await showTimePicker(context: context, initialTime: time);
          if (t != null && context.mounted) set(t);
        },
        child: Text('$label ${formatHour(time)}'),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Row(
        children: [
          button('De', from, (t) => onChanged(t, to)),
          const SizedBox(width: 12),
          button('À', to, (t) => onChanged(from, t)),
        ],
      ),
    );
  }
}

/// Résumé d'une règle en une ligne, pour la liste.
String ruleSummary(RuleDto r, Map<PlatformInt64, String> serverNames) {
  final parts = <String>[
    switch (r.severity) {
      RuleSeverityDto.alert => 'Alertes',
      RuleSeverityDto.detection => 'Détections',
      RuleSeverityDto.any => 'Alertes et détections',
    },
    r.serverId == null ? 'tous les serveurs' : (serverNames[r.serverId] ?? 'serveur supprimé'),
    r.camera == null ? 'toutes les caméras' : camLabel(r.camera!),
    if (r.labels != null) r.labels!.map((l) => labelName(label: l)).join(', '),
    if (r.zones != null) 'zones ${r.zones!.join(', ')}',
    if (r.minScore > 0) 'score ≥ ${(r.minScore * 100).round()} %',
    if (r.confirmSecs.toInt() > 0) 'présence ≥ ${r.confirmSecs} s',
    if (r.skipKnown) 'inconnus seulement',
    if (r.cooldownMin.toInt() > 0) 'au plus toutes les ${r.cooldownMin} min',
    daysLabel(r.daysMask),
    if (r.quietFrom != null) 'silence ${r.quietFrom}–${r.quietTo}',
    if (r.modes.toInt() != _allModes) 'mode ${modesLabel(r.modes)}',
  ];
  return parts.join(' · ');
}

String styleName(RuleStyleDto s) => switch (s) {
  RuleStyleDto.urgent => 'Urgente',
  RuleStyleDto.normal => 'Normale',
  RuleStyleDto.silent => 'Silencieuse',
};

IconData styleIcon(RuleStyleDto s) => switch (s) {
  RuleStyleDto.urgent => Icons.notification_important_outlined,
  RuleStyleDto.normal => Icons.notifications_outlined,
  RuleStyleDto.silent => Icons.notifications_off_outlined,
};

/// Règles de notification : une alerte est notifiée si au moins une règle l'accepte.
class RulesScreen extends StatefulWidget {
  const RulesScreen({super.key});

  @override
  State<RulesScreen> createState() => _RulesScreenState();
}

class _RulesScreenState extends State<RulesScreen> {
  late Future<(List<RuleDto>, List<ServerView>)> _data = _load();

  Future<(List<RuleDto>, List<ServerView>)> _load() async {
    final rules = await listRules();
    // Un canal Android par règle : créé ici pour que son et vibration se règlent avant la première alerte.
    platform.invokeMethod('ruleChannels', [
      for (final r in rules) {'id': r.id.toInt(), 'name': r.name, 'style': r.style.name},
    ]);
    return (rules, await listServers());
  }

  void _reload() => setState(() {
    _data = _load();
  });

  Future<void> _edit(List<ServerView> servers, [RuleDto? rule]) async {
    final saved = await openScreen<bool>(context, RuleForm(rule: rule, servers: servers));
    if (saved == true && mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _data,
      builder: (context, snap) {
        final data = snap.data;
        return Scaffold(
          appBar: AppBar(title: const Text('Règles de notification')),
          floatingActionButton: data == null
              ? null
              : FloatingActionButton.extended(
                  onPressed: () => _edit(data.$2),
                  icon: const Icon(Icons.add),
                  label: const Text('Ajouter une règle'),
                ),
          body: SafeArea(
            top: false,
            child: switch (snap) {
              AsyncSnapshot(hasError: true) => ErrorView(snap.error!, onRetry: _reload),
              _ when data == null => const Loading(),
              _ => _list(data.$1, data.$2),
            },
          ),
        );
      },
    );
  }

  /// Active ou met en pause une règle sans la supprimer.
  Future<void> _toggle(RuleDto r, bool enabled) async {
    try {
      await saveRule(
        rule: RuleDto(
          id: r.id,
          serverId: r.serverId,
          camera: r.camera,
          labels: r.labels,
          zones: r.zones,
          severity: r.severity,
          minScore: r.minScore,
          quietFrom: r.quietFrom,
          quietTo: r.quietTo,
          daysMask: r.daysMask,
          enabled: enabled,
          name: r.name,
          style: r.style,
          image: r.image,
          cooldownMin: r.cooldownMin,
          confirmSecs: r.confirmSecs,
          skipKnown: r.skipKnown,
          modes: r.modes,
        ),
      );
    } catch (e) {
      if (mounted) say(context, describeError(e));
    }
    if (mounted) _reload();
  }

  Widget _list(List<RuleDto> rules, List<ServerView> servers) {
    final names = {for (final s in servers) s.id: s.name};
    final colors = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      children: [
        if (rules.isEmpty)
          const Notice('Aucune règle : aucune notification.', icon: Icons.notifications_off_outlined, error: true)
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Text(
              'Une alerte est notifiée dès qu\'une règle l\'accepte. Si plusieurs l\'acceptent, la plus insistante l\'emporte.',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          ),
        for (final r in rules)
          SettingsCard(
            children: [
              ListTile(
                leading: Icon(r.enabled ? styleIcon(r.style) : Icons.notifications_paused_outlined),
                title: Text(r.name ?? 'Règle ${styleName(r.style).toLowerCase()}'),
                subtitle: Text(ruleSummary(r, names)),
                onTap: () => _edit(servers, r),
                trailing: Switch(value: r.enabled, onChanged: (v) => _toggle(r, v)),
              ),
            ],
          ),
        const SectionTitle('Essai et présentation'),
        SettingsCard(
          children: [
            NavTile(
              icon: Icons.notification_add_outlined,
              title: 'Simuler une alerte',
              subtitle: 'Avec vos règles et l\'image actuelle d\'une caméra',
              onTap: () => showSimulation(context, servers),
            ),
            if (!isTv)
              NavTile(
                icon: Icons.smart_button_outlined,
                title: 'Boutons des notifications',
                subtitle: chosenActions().map((a) => notificationActions[a]!.$1).join(', '),
                onTap: () async {
                  await showModalBottomSheet<void>(
                    context: context,
                    showDragHandle: true,
                    isScrollControlled: true,
                    builder: (_) => const _ActionsSheet(),
                  );
                  if (mounted) setState(() {});
                },
              ),
            if (!isTv)
              NavTile(
                icon: Icons.watch_outlined,
                title: 'Montre',
                subtitle: watchChoices[uiPrefs['watch'] ?? 'all']!,
                onTap: () async {
                  await showModalBottomSheet<void>(
                    context: context,
                    showDragHandle: true,
                    isScrollControlled: true,
                    useSafeArea: true,
                    builder: (_) => const _ActionsSheet(watch: true),
                  );
                  if (mounted) setState(() {});
                },
              ),
          ],
        ),
      ],
    );
  }
}

/// Images possibles d'une alerte.
const ruleImages = {
  RuleImageDto.scene: (Icons.crop_16_9, 'Autour de l\'action (cadrage de Frigate)'),
  RuleImageDto.zoom: (Icons.center_focus_strong_outlined, 'Zoom sur l\'objet détecté'),
  RuleImageDto.full: (Icons.image_outlined, 'Image entière de la caméra'),
  RuleImageDto.boxed: (Icons.highlight_alt, 'Image entière, objet encadré'),
  RuleImageDto.hidden: (Icons.hide_image_outlined, 'Sans image'),
};

/// Boutons possibles d'une notification (mêmes clés que Notifier.kt).
const notificationActions = {
  'clip': ('Ouvrir le clip', Icons.movie_outlined),
  'live': ('Voir le direct', Icons.videocam_outlined),
  'seen': ('Marquer vue', Icons.done),
  'false': ('Ce n\'était rien', Icons.thumb_down_outlined),
  'snooze': ('Silence 1 h', Icons.notifications_paused_outlined),
};

/// Alertes recopiées sur une montre Wear OS (mêmes clés que Notifier.kt).
const watchChoices = {'all': 'Toutes les alertes', 'urgent': 'Alertes urgentes seulement', 'none': 'Aucune alerte'};

List<String> chosenActions({bool watch = false}) => [
  for (final a
      in (watch ? uiPrefs['watchActions'] ?? 'seen,false,snooze' : uiPrefs['notifActions'] ?? 'clip,false,snooze')
          .split(','))
    if (notificationActions.containsKey(a)) a,
];

/// Boutons du téléphone (trois au plus : la limite d'Android), ou réglages de la montre.
class _ActionsSheet extends StatefulWidget {
  const _ActionsSheet({this.watch = false});
  final bool watch;

  @override
  State<_ActionsSheet> createState() => _ActionsSheetState();
}

class _ActionsSheetState extends State<_ActionsSheet> {
  late final _chosen = chosenActions(watch: widget.watch);

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        if (widget.watch) ...[
          ListTile(
            title: Text('Montre', style: Theme.of(context).textTheme.titleMedium),
            subtitle: const Text(
              'Une montre Wear OS associée à ce téléphone reçoit les alertes, avec leur image, sans app à y installer. '
              'L\'image se choisit dans chaque règle.',
            ),
          ),
          RadioGroup<String>(
            groupValue: uiPrefs['watch'] ?? 'all',
            onChanged: (v) => setState(() => savePref('watch', v == 'all' ? null : v)),
            child: Column(
              children: [
                for (final MapEntry(:key, :value) in watchChoices.entries)
                  RadioListTile(value: key, title: Text(value)),
              ],
            ),
          ),
        ],
        ListTile(
          title: Text(
            widget.watch ? 'Boutons sur la montre' : 'Boutons des notifications',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          subtitle: Text(
            widget.watch
                ? 'Dans l\'ordre où vous les cochez. Aucun : les mêmes que sur le téléphone.'
                : 'Trois au plus, dans l\'ordre où vous les cochez.',
          ),
        ),
        for (final MapEntry(key: id, value: (label, icon)) in notificationActions.entries)
          CheckboxListTile(
            secondary: Icon(icon),
            title: Text(label),
            subtitle: widget.watch && (id == 'clip' || id == 'live') ? const Text('S\'ouvre sur le téléphone') : null,
            value: _chosen.contains(id),
            enabled: widget.watch || _chosen.contains(id) || _chosen.length < 3,
            onChanged: (on) => setState(() {
              on! ? _chosen.add(id) : _chosen.remove(id);
              savePref(widget.watch ? 'watchActions' : 'notifActions', _chosen.join(','));
            }),
          ),
      ],
    ),
  );
}

/// Choisit une caméra et un objet, puis fait passer une alerte d'essai par les règles et l'affichage réels.
Future<void> showSimulation(BuildContext context, List<ServerView> servers) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => _SimulationSheet(servers: servers),
);

class _SimulationSheet extends StatefulWidget {
  const _SimulationSheet({required this.servers});
  final List<ServerView> servers;

  @override
  State<_SimulationSheet> createState() => _SimulationSheetState();
}

class _SimulationSheetState extends State<_SimulationSheet> {
  late ServerView _server = widget.servers.first;
  late Future<List<CameraView>> _cameras = _load();
  String? _camera, _label;
  bool _busy = false;
  String? _result;
  String? _blocked; // ce qui empêche l'affichage, d'après Android

  Future<List<CameraView>> _load() async => rememberLabels(await listCameras(serverId: _server.id));

  Future<void> _go(CameraView camera, String label) async {
    setState(() {
      _busy = true;
      _result = _blocked = null;
    });
    String result;
    String? blocked;
    try {
      final alert = await simulateAlert(serverId: _server.id, camera: camera.name, label: label);
      blocked = await platform.invokeMethod<String>('showAlert', {'json': alert.json, 'image': alert.image});
      result = switch (blocked) {
        'notifications' => 'Android bloque les notifications de VIGYNOX : autorisez-les dans ses réglages.',
        'overlay' => 'Rien ne s\'affiche : Android n\'autorise pas VIGYNOX à s\'afficher par-dessus les autres apps.',
        'off' => 'Rien ne s\'affiche : les fenêtres d\'alerte sont désactivées sur cette télé.',
        'camera' => 'Rien ne s\'affiche : cette caméra n\'est pas choisie dans les fenêtres d\'alerte.',
        'silent' => 'Rien ne s\'affiche : la règle est silencieuse, sans fenêtre sur la télé.',
        final other? => 'La télé a refusé la fenêtre : $other',
        null when alert.muted == null => 'Envoyée. Une vraie alerte de ce type s\'afficherait de la même façon.',
        null => 'Envoyée pour l\'essai, mais une vraie alerte serait restée muette : ${alert.muted}.',
      };
    } catch (e) {
      result = describeError(e);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _result = result;
        _blocked = blocked;
      });
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: FutureBuilder(
        future: _cameras,
        builder: (context, snap) {
          if (snap.hasError) {
            return ErrorView(
              snap.error!,
              onRetry: () => setState(() {
                _cameras = _load();
              }),
            );
          }
          final cams = snap.data;
          if (cams == null) return const Padding(padding: EdgeInsets.all(48), child: Loading());
          if (cams.isEmpty) return const EmptyList('Aucune caméra sur ce serveur.');
          final camera = cams.where((c) => c.name == _camera).firstOrNull ?? cams.first;
          final labels = camera.labels.isEmpty ? ['person'] : camera.labels;
          final label = labels.contains(_label) ? _label! : labels.first;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Simuler une alerte', style: Theme.of(context).textTheme.titleMedium),
              if (widget.servers.length > 1)
                ChoiceTile(
                  icon: Icons.dns_outlined,
                  title: 'Serveur',
                  value: _server.id,
                  choices: {for (final s in widget.servers) s.id: s.name},
                  onChanged: (id) => setState(() {
                    _server = widget.servers.firstWhere((s) => s.id == id);
                    _cameras = _load();
                  }),
                ),
              ChoiceTile(
                icon: Icons.videocam_outlined,
                title: 'Caméra',
                value: camera.name,
                choices: {for (final c in cams) c.name: c.label},
                onChanged: (v) => setState(() => _camera = v),
              ),
              ChoiceTile(
                icon: Icons.category_outlined,
                title: 'Objet',
                value: label,
                choices: {for (final l in labels) l: labelName(label: l)},
                onChanged: (v) => setState(() => _label = v),
              ),
              const SizedBox(height: 8),
              if (_result != null)
                Notice(
                  _result!,
                  error: _blocked != null,
                  action: const ['overlay', 'off', 'camera'].contains(_blocked)
                      ? FilledButton(
                          onPressed: () {
                            setState(() => _result = _blocked = null); // périmé au retour
                            openScreen(context, const TvPopupScreen());
                          },
                          child: const Text('Corriger'),
                        )
                      : null,
                ),
              FilledButton.icon(
                autofocus: isTv,
                onPressed: _busy ? null : () => _go(camera, label),
                icon: const Icon(Icons.notifications_active_outlined),
                label: const Text('Envoyer l\'alerte d\'essai'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class RuleForm extends StatefulWidget {
  const RuleForm({super.key, this.rule, required this.servers});
  final RuleDto? rule;
  final List<ServerView> servers;

  @override
  State<RuleForm> createState() => _RuleFormState();
}

class _RuleFormState extends State<RuleForm> {
  late final _name = TextEditingController(text: widget.rule?.name);
  late PlatformInt64? _server = widget.rule?.serverId;
  late String? _camera = widget.rule?.camera;
  late final Set<String> _labels = {...?widget.rule?.labels};
  late final Set<String> _zones = {...?widget.rule?.zones};
  late RuleSeverityDto _severity = widget.rule?.severity ?? RuleSeverityDto.alert;
  late double _minScore = widget.rule?.minScore ?? 0;
  late int _days = widget.rule?.daysMask ?? _allDays;
  late TimeOfDay? _quietFrom = parseHour(widget.rule?.quietFrom);
  late TimeOfDay? _quietTo = parseHour(widget.rule?.quietTo);
  late RuleStyleDto _style = widget.rule?.style ?? RuleStyleDto.normal;
  late RuleImageDto _image = widget.rule?.image ?? RuleImageDto.scene;
  late int _cooldown = widget.rule?.cooldownMin ?? 0;
  late int _confirm = widget.rule?.confirmSecs ?? 0;
  late bool _skipKnown = widget.rule?.skipKnown ?? false;
  late int _modes = widget.rule?.modes ?? _allModes;
  // Caméras de chaque serveur : choix proposés pour caméra, objets et zones.
  Map<PlatformInt64, List<CameraView>> _cameras = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadCameras();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _loadCameras() async {
    final entries = await Future.wait(
      widget.servers.map((s) async {
        try {
          return MapEntry(s.id, rememberLabels(await listCameras(serverId: s.id)));
        } catch (_) {
          return MapEntry(s.id, <CameraView>[]); // serveur injoignable : pas de suggestions
        }
      }),
    );
    if (mounted) setState(() => _cameras = Map.fromEntries(entries));
  }

  List<CameraView> get _serverCameras => _server == null ? const [] : (_cameras[_server] ?? const []);

  /// Choix possibles, plus ceux déjà enregistrés (caméra renommée, serveur injoignable…).
  List<String> _choices(Iterable<String> available, Set<String> selected) =>
      ({...available, ...selected}.toList()..sort());

  Future<void> _save() async {
    if (_days == 0) return say(context, 'Choisissez au moins un jour.');
    if (_modes == 0) return say(context, 'Choisissez au moins un mode.');
    setState(() => _busy = true);
    try {
      await saveRule(
        rule: RuleDto(
          id: widget.rule?.id ?? 0,
          serverId: _server,
          camera: _camera,
          labels: _labels.isEmpty ? null : (_labels.toList()..sort()),
          zones: _zones.isEmpty ? null : (_zones.toList()..sort()),
          severity: _severity,
          minScore: _minScore,
          quietFrom: _quietFrom == null ? null : formatHour(_quietFrom!),
          quietTo: _quietTo == null ? null : formatHour(_quietTo!),
          daysMask: _days,
          enabled: widget.rule?.enabled ?? true,
          name: _name.text,
          style: _style,
          image: _image,
          cooldownMin: _cooldown,
          confirmSecs: _confirm,
          skipKnown: _skipKnown,
          modes: _modes,
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) say(context, describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    setState(() => _busy = true);
    try {
      await deleteRule(id: widget.rule!.id);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) say(context, describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final cams = _serverCameras;
    final camera = cams.where((c) => c.name == _camera).firstOrNull;
    final labelChoices = _choices(
      (_server == null ? _cameras.values.expand((l) => l) : (camera == null ? cams : [camera])).expand((c) => c.labels),
      _labels,
    );
    final zoneChoices = _choices(camera?.zones ?? const [], _zones);
    // Valeur enregistrée hors des choix habituels : gardée dans la liste.
    Map<int, String> delays(List<int> values, int current, String none, String unit) => {
      for (final v in {...values, current}.toList()..sort()) v: v == 0 ? none : '$v $unit',
    };

    Widget chips(List<String> choices, Set<String> selected, String none, {String Function(String)? show}) =>
        choices.isEmpty
        ? Text(none, style: text.bodySmall)
        : Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final c in choices)
                FilterChip(
                  label: Text(show?.call(c) ?? c),
                  selected: selected.contains(c),
                  onSelected: (on) => setState(() => on ? selected.add(c) : selected.remove(c)),
                ),
            ],
          );

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.rule == null ? 'Nouvelle règle' : 'Modifier la règle'),
        actions: [
          if (widget.rule != null)
            IconButton(tooltip: 'Supprimer', onPressed: _busy ? null : _delete, icon: const Icon(Icons.delete_outline)),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton(onPressed: _busy ? null : _save, child: const Text('Enregistrer')),
        ),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: pagePadding,
          children: [
            TextField(
              controller: _name,
              maxLength: 60,
              decoration: const InputDecoration(
                labelText: 'Nom (facultatif)',
                hintText: 'Inconnu devant la porte',
                counterText: '',
              ),
            ),
            const SectionTitle('Type'),
            SegmentedButton<RuleSeverityDto>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: RuleSeverityDto.alert, label: FitText('Alertes')),
                ButtonSegment(value: RuleSeverityDto.detection, label: FitText('Détections')),
                ButtonSegment(value: RuleSeverityDto.any, label: FitText('Les deux')),
              ],
              selected: {_severity},
              onSelectionChanged: (s) => setState(() => _severity = s.first),
            ),
            const SectionTitle('Où'),
            DropdownButtonFormField<PlatformInt64?>(
              isExpanded: true,
              initialValue: _server,
              decoration: const InputDecoration(labelText: 'Serveur'),
              items: [
                const DropdownMenuItem(value: null, child: Text('Tous les serveurs')),
                for (final s in widget.servers) DropdownMenuItem(value: s.id, child: Text(s.name)),
              ],
              onChanged: (v) => setState(() {
                _server = v;
                _camera = null; // les caméras dépendent du serveur
                _zones.clear();
              }),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              isExpanded: true,
              key: ValueKey(_server), // remet le champ à zéro quand le serveur change
              initialValue: _camera,
              decoration: InputDecoration(
                labelText: 'Caméra',
                helperText: _server == null ? 'Choisissez un serveur pour filtrer par caméra' : null,
              ),
              items: [
                const DropdownMenuItem(value: null, child: Text('Toutes les caméras')),
                for (final c in _choices(cams.map((c) => c.name), {?_camera}))
                  DropdownMenuItem(value: c, child: Text(camLabel(c))),
              ],
              onChanged: _server == null
                  ? null
                  : (v) => setState(() {
                      _camera = v;
                      _zones.clear();
                    }),
            ),
            const SectionTitle('Zones (aucune choisie = toutes)'),
            chips(zoneChoices, _zones, 'Choisissez une caméra pour filtrer par zone.'),
            const SectionTitle('Objets (aucun choisi = tous)'),
            chips(labelChoices, _labels, 'Liste indisponible : serveur injoignable.', show: (l) => labelName(label: l)),
            const SectionTitle('Contre le bruit'),
            SettingsCard(
              children: [
                ListTile(
                  leading: const Icon(Icons.percent),
                  title: Text('Score minimum : ${_minScore == 0 ? 'aucun' : '${(_minScore * 100).round()} %'}'),
                  subtitle: Slider(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    value: _minScore,
                    divisions: 20,
                    label: '${(_minScore * 100).round()} %',
                    onChanged: (v) => setState(() => _minScore = v),
                  ),
                ),
                ChoiceTile(
                  icon: Icons.timer_outlined,
                  title: 'Présence minimale',
                  subtitle: 'Ignore ce qui ne fait que passer',
                  value: _confirm,
                  choices: delays(const [0, 3, 5, 10, 20, 30, 45], _confirm, 'Aucune', 's'),
                  onChanged: (v) => setState(() => _confirm = v),
                ),
                ChoiceTile(
                  icon: Icons.hourglass_bottom,
                  title: 'Pause entre deux alertes',
                  subtitle: 'Pour une même caméra',
                  value: _cooldown,
                  choices: delays(const [0, 1, 2, 5, 10, 15, 30, 60], _cooldown, 'Aucune', 'min'),
                  onChanged: (v) => setState(() => _cooldown = v),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.face_outlined),
                  title: const Text('Ignorer les personnes reconnues'),
                  subtitle: const Text(
                    'Demande la reconnaissance faciale de Frigate. L\'alerte attend 10 s que le visage soit reconnu.',
                  ),
                  value: _skipKnown,
                  onChanged: (v) => setState(() => _skipKnown = v),
                ),
              ],
            ),
            const SectionTitle('Présentation'),
            SegmentedButton<RuleStyleDto>(
              showSelectedIcon: false,
              segments: [for (final s in RuleStyleDto.values) ButtonSegment(value: s, label: FitText(styleName(s)))],
              selected: {_style},
              onSelectionChanged: (s) => setState(() => _style = s.first),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
              child: Text(switch (_style) {
                RuleStyleDto.urgent =>
                  'Sonne comme une alarme, même en « Ne pas déranger » si Android y autorise les alarmes.',
                RuleStyleDto.normal => 'Son et bandeau en haut de l\'écran.',
                RuleStyleDto.silent =>
                  'Ni son ni bandeau${isTv ? ', ni fenêtre sur la télé' : ''} : elle attend dans le volet.',
              }, style: text.bodySmall),
            ),
            SettingsCard(
              children: [
                NavTile(
                  icon: Icons.image_outlined,
                  title: 'Image',
                  subtitle: ruleImages[_image]!.$2,
                  onTap: () async {
                    final v = await pickAction(context, 'Image de l\'alerte', [
                      for (final MapEntry(key: k, value: (icon, label)) in ruleImages.entries) (k, icon, label),
                    ]);
                    if (v != null && mounted) setState(() => _image = v);
                  },
                ),
                if (widget.rule != null && !isTv)
                  NavTile(
                    icon: Icons.music_note_outlined,
                    title: 'Son et vibration',
                    subtitle: 'Propres à cette règle, dans les réglages Android',
                    onTap: () async {
                      // Le canal du style enregistré : changer de style se fait d'abord ici, puis « Enregistrer ».
                      final r = widget.rule!;
                      final ok = await platform.invokeMethod<bool>('openRuleChannel', {
                        'id': r.id.toInt(),
                        'name': r.name,
                        'style': r.style.name,
                      });
                      if (ok == false && context.mounted) say(context, 'Réglage absent de cet appareil.');
                    },
                  ),
              ],
            ),
            const SectionTitle('Modes'),
            Wrap(
              spacing: 8,
              children: [
                for (final (i, m) in alertModes.indexed)
                  FilterChip(
                    avatar: Icon(m.$2, size: 18),
                    showCheckmark: false,
                    label: Text(m.$1),
                    selected: _modes & (1 << i) != 0,
                    onSelected: (_) => setState(() => _modes ^= 1 << i),
                  ),
              ],
            ),
            const SectionTitle('Jours'),
            Wrap(
              spacing: 6,
              children: [
                for (var i = 0; i < 7; i++)
                  FilterChip(
                    showCheckmark: false,
                    label: Text(_dayLetter[i], semanticsLabel: _dayShort[i]),
                    selected: _days & (1 << i) != 0,
                    onSelected: (_) => setState(() => _days ^= 1 << i),
                  ),
              ],
            ),
            const SectionTitle('Heures silencieuses'),
            SettingsCard(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.bedtime_outlined),
                  title: const Text('Pas de notification pendant une plage'),
                  value: _quietFrom != null,
                  onChanged: (on) => setState(() {
                    _quietFrom = on ? const TimeOfDay(hour: 22, minute: 0) : null;
                    _quietTo = on ? const TimeOfDay(hour: 7, minute: 0) : null;
                  }),
                ),
                if (_quietFrom != null)
                  HourRange(
                    from: _quietFrom!,
                    to: _quietTo!,
                    onChanged: (from, to) => setState(() {
                      _quietFrom = from;
                      _quietTo = to;
                    }),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
