import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'src/rust/api/admin.dart';
import 'src/rust/api/browse.dart';
import 'src/rust/api/core.dart';
import 'ui.dart';

/// Icônes Lucide de l'interface Frigate proposées ici, avec leur équivalent Material.
/// Une icône inconnue de Frigate s'affiche avec l'icône par défaut de son interface.
const groupIcons = <String, IconData>{
  'LuCamera': Icons.videocam_outlined,
  'LuHouse': Icons.home_outlined,
  'LuDoorOpen': Icons.door_front_door_outlined,
  'LuCar': Icons.directions_car_outlined,
  'LuTrees': Icons.park_outlined,
  'LuWarehouse': Icons.warehouse_outlined,
  'LuDog': Icons.pets_outlined,
  'LuBaby': Icons.child_care_outlined,
  'LuBike': Icons.pedal_bike_outlined,
  'LuShield': Icons.shield_outlined,
  'LuMoon': Icons.nightlight_outlined,
  'LuStar': Icons.star_outline,
};

IconData groupIcon(String name) => groupIcons[name] ?? Icons.grid_view;

/// Groupes de caméras de Frigate : création, modification, suppression (administrateurs).
class CameraGroupsScreen extends StatefulWidget {
  const CameraGroupsScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<CameraGroupsScreen> createState() => _CameraGroupsScreenState();
}

class _CameraGroupsScreenState extends State<CameraGroupsScreen> {
  late Future<List<CameraGroupView>> _groups = cameraGroups(serverId: widget.server.id);
  late final Future<List<CameraView>> _cameras = listCameras(serverId: widget.server.id);

  void _reload() => setState(() {
    _groups = cameraGroups(serverId: widget.server.id);
  });

  Future<void> _edit(List<CameraGroupView> groups, CameraGroupView? group) async {
    final cameras = await _cameras.catchError((_) => <CameraView>[]);
    if (!mounted) return;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _GroupEditor(
          server: widget.server,
          group: group,
          cameras: [for (final c in cameras) c.name],
          taken: [
            for (final g in groups)
              if (g != group) g.name,
          ],
          // Nouveau groupe : à la fin.
          order: group?.order ?? (groups.isEmpty ? 1 : groups.map((g) => g.order).reduce((a, b) => a > b ? a : b) + 1),
        ),
      ),
    );
    if (saved == true) _reload();
  }

  Future<void> _delete(CameraGroupView g) async {
    if (!await confirmAction(
      context,
      'Supprimer « ${g.name} » ?',
      'Les caméras ne sont pas touchées.',
      action: 'Supprimer',
    )) {
      return;
    }
    if (!mounted) return;
    if (await runAction(
      context,
      () => deleteCameraGroup(serverId: widget.server.id, name: g.name),
      'Groupe supprimé',
    )) {
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _groups,
      builder: (context, snap) {
        final groups = snap.data;
        return Scaffold(
          appBar: AppBar(title: const Text('Groupes de caméras')),
          floatingActionButton: groups == null
              ? null
              : FloatingActionButton.extended(
                  onPressed: () => _edit(groups, null),
                  icon: const Icon(Icons.add),
                  label: const Text('Nouveau groupe'),
                ),
          body: SafeArea(
            top: false,
            child: snap.hasError
                ? ErrorView(snap.error!, server: widget.server, onRetry: _reload)
                : groups == null
                ? const Loading()
                : groups.isEmpty
                ? const EmptyList('Aucun groupe : créez-en un pour ne voir que certaines caméras.')
                : ListView(
                    padding: const EdgeInsets.only(bottom: 96), // le bouton flottant ne cache pas le dernier groupe
                    children: [
                      for (final g in groups)
                        ListTile(
                          leading: Icon(groupIcon(g.icon)),
                          title: Text(g.name),
                          subtitle: Text(g.cameras.join(', '), maxLines: 2, overflow: TextOverflow.ellipsis),
                          onTap: () => _edit(groups, g),
                          trailing: IconButton(
                            tooltip: 'Supprimer',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _delete(g),
                          ),
                        ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _GroupEditor extends StatefulWidget {
  const _GroupEditor({
    required this.server,
    required this.group,
    required this.cameras,
    required this.taken,
    required this.order,
  });
  final ServerView server;
  final CameraGroupView? group;
  final List<String> cameras;
  final List<String> taken;
  final int order;

  @override
  State<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends State<_GroupEditor> {
  late final _name = TextEditingController(text: widget.group?.name ?? '');
  late String _icon = widget.group?.icon ?? 'LuCamera';
  late final Set<String> _selected = {...?widget.group?.cameras};
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim().replaceAll(RegExp(r'\s+'), '_');
    if (widget.taken.contains(name)) {
      say(context, 'Un groupe porte déjà ce nom');
      return;
    }
    setState(() => _saving = true);
    // Caméras dans l'ordre de Frigate.
    final cameras = [
      for (final c in widget.cameras)
        if (_selected.contains(c)) c,
    ];
    final ok = await runAction(
      context,
      () => saveCameraGroup(
        serverId: widget.server.id,
        oldName: widget.group?.name,
        name: name,
        cameras: cameras,
        icon: _icon,
        order: widget.order,
      ),
      'Groupe enregistré',
    );
    if (!mounted) return;
    ok ? Navigator.of(context).pop(true) : setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.group == null ? 'Nouveau groupe' : 'Modifier le groupe')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _name,
              maxLength: 64,
              decoration: const InputDecoration(
                labelText: 'Nom',
                helperText: 'Lettres, chiffres, _ et - ; pas « default »',
              ),
            ),
            const SizedBox(height: 16),
            const SectionTitle('Icône'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in groupIcons.entries)
                  IconButton(
                    tooltip: e.key,
                    isSelected: _icon == e.key,
                    style: IconButton.styleFrom(backgroundColor: _icon == e.key ? colors.secondaryContainer : null),
                    icon: Icon(e.value),
                    onPressed: () => setState(() => _icon = e.key),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            const SectionTitle('Caméras'),
            for (final c in widget.cameras)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(c),
                value: _selected.contains(c),
                onChanged: (v) => setState(() => v! ? _selected.add(c) : _selected.remove(c)),
              ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _saving || _selected.isEmpty ? null : _save, child: const Text('Enregistrer')),
          ],
        ),
      ),
    );
  }
}
