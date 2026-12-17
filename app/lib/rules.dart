import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64;
import 'package:material_ui/material_ui.dart';

import 'servers.dart' show describeError;
import 'src/rust/api/core.dart';
import 'src/rust/api/browse.dart' show labelName;

const _dayShort = ['lun', 'mar', 'mer', 'jeu', 'ven', 'sam', 'dim'];
const _dayLetter = ['L', 'M', 'M', 'J', 'V', 'S', 'D'];
const _allDays = 127;

String daysLabel(int mask) => switch (mask) {
  _allDays => 'tous les jours',
  0x1F => 'lun–ven',
  0x60 => 'week-end',
  _ => [
    for (var i = 0; i < 7; i++)
      if (mask & (1 << i) != 0) _dayShort[i],
  ].join(', '),
};

/// Résumé d'une règle en une ligne, pour la liste.
String ruleSummary(RuleDto r, Map<PlatformInt64, String> serverNames) {
  final parts = <String>[
    switch (r.severity) {
      RuleSeverityDto.alert => 'Alertes',
      RuleSeverityDto.detection => 'Détections',
      RuleSeverityDto.any => 'Alertes et détections',
    },
    r.serverId == null ? 'tous les serveurs' : (serverNames[r.serverId] ?? 'serveur supprimé'),
    r.camera ?? 'toutes les caméras',
    if (r.labels != null) r.labels!.map((l) => labelName(label: l)).join(', '),
    if (r.zones != null) 'zones ${r.zones!.join(', ')}',
    if (r.minScore > 0) 'score ≥ ${(r.minScore * 100).round()} %',
    daysLabel(r.daysMask),
    if (r.quietFrom != null) 'silence ${r.quietFrom}–${r.quietTo}',
  ];
  return parts.join(' · ');
}

/// Règles de notification : une alerte est notifiée si au moins une règle l'accepte.
class RulesScreen extends StatefulWidget {
  const RulesScreen({super.key});

  @override
  State<RulesScreen> createState() => _RulesScreenState();
}

class _RulesScreenState extends State<RulesScreen> {
  late Future<(List<RuleDto>, List<ServerView>)> _data = _load();

  Future<(List<RuleDto>, List<ServerView>)> _load() async => (await listRules(), await listServers());

  Future<void> _edit(List<ServerView> servers, [RuleDto? rule]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => RuleForm(rule: rule, servers: servers),
      ),
    );
    if (saved == true && mounted) setState(() => _data = _load());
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
                  label: const Text('Ajouter'),
                ),
          body: switch (snap) {
            AsyncSnapshot(hasError: true) => Center(child: Text(describeError(snap.error!))),
            _ when data == null => const Center(child: CircularProgressIndicator()),
            _ => _list(data.$1, data.$2),
          },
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
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(describeError(e))));
    }
    if (mounted) setState(() => _data = _load());
  }

  Widget _list(List<RuleDto> rules, List<ServerView> servers) {
    final names = {for (final s in servers) s.id: s.name};
    final colors = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Text(
            'Une alerte est notifiée dès qu\'une règle l\'accepte.',
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
        ),
        if (rules.isEmpty)
          Card(
            color: colors.errorContainer,
            child: ListTile(
              leading: Icon(Icons.notifications_off_outlined, color: colors.onErrorContainer),
              title: Text('Aucune règle : aucune notification.', style: TextStyle(color: colors.onErrorContainer)),
            ),
          ),
        for (final r in rules)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              contentPadding: const EdgeInsets.only(left: 20, right: 8, top: 8, bottom: 8),
              leading: Icon(r.enabled ? Icons.rule : Icons.notifications_paused_outlined),
              title: Text(ruleSummary(r, names), style: r.enabled ? null : TextStyle(color: colors.onSurfaceVariant)),
              onTap: () => _edit(servers, r),
              trailing: Switch(value: r.enabled, onChanged: (v) => _toggle(r, v)),
            ),
          ),
      ],
    );
  }
}

class RuleForm extends StatefulWidget {
  const RuleForm({super.key, this.rule, required this.servers});
  final RuleDto? rule;
  final List<ServerView> servers;

  @override
  State<RuleForm> createState() => _RuleFormState();
}

class _RuleFormState extends State<RuleForm> {
  late PlatformInt64? _server = widget.rule?.serverId;
  late String? _camera = widget.rule?.camera;
  late final Set<String> _labels = {...?widget.rule?.labels};
  late final Set<String> _zones = {...?widget.rule?.zones};
  late RuleSeverityDto _severity = widget.rule?.severity ?? RuleSeverityDto.alert;
  late double _minScore = widget.rule?.minScore ?? 0;
  late int _days = widget.rule?.daysMask ?? _allDays;
  late TimeOfDay? _quietFrom = _parse(widget.rule?.quietFrom);
  late TimeOfDay? _quietTo = _parse(widget.rule?.quietTo);
  // Caméras de chaque serveur : choix proposés pour caméra, objets et zones.
  Map<PlatformInt64, List<CameraView>> _cameras = {};
  bool _busy = false;

  static TimeOfDay? _parse(String? hhmm) {
    final p = hhmm?.split(':');
    return p == null ? null : TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
  }

  static String _fmt(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    _loadCameras();
  }

  Future<void> _loadCameras() async {
    final entries = await Future.wait(
      widget.servers.map((s) async {
        try {
          return MapEntry(s.id, await listCameras(serverId: s.id));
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
    if (_days == 0) return _snack('Choisissez au moins un jour.');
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
          quietFrom: _quietFrom == null ? null : _fmt(_quietFrom!),
          quietTo: _quietTo == null ? null : _fmt(_quietTo!),
          daysMask: _days,
          enabled: widget.rule?.enabled ?? true,
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      _snack(describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    await deleteRule(id: widget.rule!.id);
    if (mounted) Navigator.pop(context, true);
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<TimeOfDay?> _pick(TimeOfDay initial) => showTimePicker(context: context, initialTime: initial);

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget section(String title) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Text(title, style: text.titleSmall),
    );
    final cams = _serverCameras;
    final camera = cams.where((c) => c.name == _camera).firstOrNull;
    final labelChoices = _choices(
      (_server == null ? _cameras.values.expand((l) => l) : (camera == null ? cams : [camera])).expand((c) => c.labels),
      _labels,
    );
    final zoneChoices = _choices(camera?.zones ?? const [], _zones);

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
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          section('Type'),
          SegmentedButton<RuleSeverityDto>(
            segments: const [
              ButtonSegment(value: RuleSeverityDto.alert, label: Text('Alertes')),
              ButtonSegment(value: RuleSeverityDto.detection, label: Text('Détections')),
              ButtonSegment(value: RuleSeverityDto.any, label: Text('Les deux')),
            ],
            selected: {_severity},
            onSelectionChanged: (s) => setState(() => _severity = s.first),
          ),
          section('Où'),
          DropdownButtonFormField<PlatformInt64?>(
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
            key: ValueKey(_server), // remet le champ à zéro quand le serveur change
            initialValue: _camera,
            decoration: InputDecoration(
              labelText: 'Caméra',
              helperText: _server == null ? 'Choisissez un serveur pour filtrer par caméra' : null,
            ),
            items: [
              const DropdownMenuItem(value: null, child: Text('Toutes les caméras')),
              for (final c in _choices(cams.map((c) => c.name), {?_camera})) DropdownMenuItem(value: c, child: Text(c)),
            ],
            onChanged: _server == null
                ? null
                : (v) => setState(() {
                    _camera = v;
                    _zones.clear();
                  }),
          ),
          section('Objets (aucun choisi = tous)'),
          chips(labelChoices, _labels, 'Liste indisponible : serveur injoignable.', show: (l) => labelName(label: l)),
          section('Zones (aucune choisie = toutes)'),
          chips(zoneChoices, _zones, 'Choisissez une caméra pour filtrer par zone.'),
          section('Score minimum : ${_minScore == 0 ? 'aucun' : '${(_minScore * 100).round()} %'}'),
          Slider(
            value: _minScore,
            divisions: 20,
            label: '${(_minScore * 100).round()} %',
            onChanged: (v) => setState(() => _minScore = v),
          ),
          section('Jours'),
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
          section('Heures silencieuses'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Pas de notification pendant une plage'),
            value: _quietFrom != null,
            onChanged: (on) => setState(() {
              _quietFrom = on ? const TimeOfDay(hour: 22, minute: 0) : null;
              _quietTo = on ? const TimeOfDay(hour: 7, minute: 0) : null;
            }),
          ),
          if (_quietFrom != null)
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () async {
                      final t = await _pick(_quietFrom!);
                      if (t != null) setState(() => _quietFrom = t);
                    },
                    child: Text('De ${_fmt(_quietFrom!)}'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () async {
                      final t = await _pick(_quietTo!);
                      if (t != null) setState(() => _quietTo = t);
                    },
                    child: Text('À ${_fmt(_quietTo!)}'),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _save,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    );
  }
}
