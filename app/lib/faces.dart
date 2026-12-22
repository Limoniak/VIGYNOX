import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'review.dart' show dayLabel, hourMinute, localTime;
import 'servers.dart' show platform;
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart';
import 'ui.dart';

enum _Act { assign, reprocess, move, delete }

/// Bibliothèque de visages Frigate : reconnaissances récentes à trier, personnes connues.
class FaceLibraryScreen extends StatefulWidget {
  const FaceLibraryScreen({super.key, required this.server});
  final ServerView server;

  @override
  State<FaceLibraryScreen> createState() => _FaceLibraryScreenState();
}

class _FaceLibraryScreenState extends State<FaceLibraryScreen> {
  late Future<FaceLibrary> _lib = faceLibrary(serverId: widget.server.id);

  void _reload() => setState(() {
    _lib = faceLibrary(serverId: widget.server.id);
  });

  Future<void> _do(Future<void> Function() action, String done) async {
    if (await runAction(context, action, done)) _reload();
  }

  List<String> _names(FaceLibrary lib) => [for (final f in lib.faces) f.name];

  Future<void> _recent(FaceLibrary lib, RecentFace f) async {
    final id = widget.server.id;
    final act = await imageActions<_Act>(context, f.url, _recentCaption(f), [
      (_Act.assign, Icons.person_add_alt, 'Attribuer à une personne'),
      (_Act.reprocess, Icons.refresh, 'Relancer la reconnaissance'),
      (_Act.delete, Icons.delete_outline, 'Supprimer'),
    ]);
    if (!mounted || act == null) return;
    switch (act) {
      case _Act.assign:
        final name = await chooseName(context, 'Qui est-ce ?', _names(lib));
        if (name != null && mounted) {
          await _do(() => trainFace(serverId: id, name: name, trainingFile: f.file), 'Visage attribué à $name');
        }
      case _Act.reprocess:
        await _do(() => reprocessFace(serverId: id, trainingFile: f.file), 'Reconnaissance relancée');
      case _Act.delete:
        await _do(() => deleteFaceImages(serverId: id, name: 'train', files: [f.file]), 'Image supprimée');
      case _Act.move:
        break;
    }
  }

  Future<void> _clearRecent(FaceLibrary lib) async {
    if (!await confirmAction(
      context,
      'Vider les récents ?',
      '${lib.recent.length} images seront supprimées de Frigate.',
      action: 'Supprimer',
    )) {
      return;
    }
    if (!mounted) return;
    await _do(
      () => deleteFaceImages(serverId: widget.server.id, name: 'train', files: [for (final f in lib.recent) f.file]),
      'Récents vidés',
    );
  }

  Future<void> _newPerson() async {
    final name = await chooseName(context, 'Nouvelle personne', const [], hint: 'Nom');
    if (name != null && mounted) await _do(() => createFace(serverId: widget.server.id, name: name), '$name ajouté');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Visages')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newPerson,
        icon: const Icon(Icons.person_add),
        label: const Text('Personne'),
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: () async => _reload(),
          child: FutureBuilder(
            future: _lib,
            builder: (context, snap) {
              if (snap.hasError) {
                return ErrorView(snap.error!, server: widget.server, onRetry: _reload);
              }
              final lib = snap.data;
              if (lib == null) return const Loading();
              final text = Theme.of(context).textTheme;
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                children: [
                  if (!lib.enabled)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'La reconnaissance faciale est désactivée dans Frigate (face_recognition.enabled).',
                        ),
                      ),
                    ),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Récents (${lib.recent.length})', style: text.titleMedium),
                      if (lib.recent.isNotEmpty)
                        TextButton(onPressed: () => _clearRecent(lib), child: const Text('Tout supprimer')),
                    ],
                  ),
                  if (lib.recent.isEmpty) const Text('Aucune reconnaissance à trier.'),
                  ImageGrid(
                    urls: [for (final f in lib.recent) f.url],
                    captions: [for (final f in lib.recent) _recentShort(f)],
                    onTap: (i) => _recent(lib, lib.recent[i]),
                  ),
                  const SizedBox(height: 16),
                  Text('Personnes (${lib.faces.length})', style: text.titleMedium),
                  for (final face in lib.faces)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                        backgroundImage: face.images.isEmpty ? null : NetworkImage(face.images.first.url),
                        onBackgroundImageError: face.images.isEmpty ? null : (_, _) {}, // initiale vide, pas d'erreur
                        child: face.images.isEmpty ? const Icon(Icons.person) : null,
                      ),
                      title: Text(face.name),
                      subtitle: Text('${face.images.length} image${face.images.length > 1 ? 's' : ''}'),
                      onTap: () async {
                        await Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => _PersonScreen(server: widget.server, face: face, others: _names(lib)),
                          ),
                        );
                        _reload();
                      },
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

String _recentShort(RecentFace f) {
  final name = f.name == null || f.name == 'unknown' ? '?' : f.name!;
  return f.score == null ? name : '$name ${(f.score! * 100).round()} %';
}

String _recentCaption(RecentFace f) {
  final t = f.time;
  final when = t == null ? '' : ' · ${dayLabel(localTime(t), DateTime.now())} ${hourMinute(localTime(t))}';
  return 'Proposé : ${_recentShort(f)}$when';
}

/// Images d'une personne : ajouter une photo, renommer, déplacer ou supprimer des images.
class _PersonScreen extends StatefulWidget {
  const _PersonScreen({required this.server, required this.face, required this.others});
  final ServerView server;
  final FaceGroup face;
  final List<String> others;

  @override
  State<_PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends State<_PersonScreen> {
  late String _name = widget.face.name;
  late List<LibraryImage> _images = widget.face.images;

  Future<void> _refresh() async {
    final lib = await faceLibrary(serverId: widget.server.id);
    final face = lib.faces.where((f) => f.name == _name).firstOrNull;
    if (mounted) setState(() => _images = face?.images ?? []);
  }

  Future<void> _upload() async {
    final Uint8List? data;
    try {
      data = await platform.invokeMethod<Uint8List>('pickImage');
    } catch (e) {
      if (mounted) say(context, '$e');
      return;
    }
    if (data == null || !mounted) return;
    if (await runAction(
      context,
      () => uploadFace(serverId: widget.server.id, name: _name, data: data!),
      'Photo ajoutée',
    )) {
      await _refresh();
    }
  }

  Future<void> _rename() async {
    final name = await chooseName(context, 'Renommer $_name', const [], hint: 'Nouveau nom');
    if (name == null || !mounted) return;
    if (await runAction(
      context,
      () => renameFace(serverId: widget.server.id, name: _name, newName: name),
      'Renommé en $name',
    )) {
      setState(() => _name = name.replaceAll(' ', '_'));
    }
  }

  Future<void> _deleteAll() async {
    if (!await confirmAction(
      context,
      'Supprimer $_name ?',
      'Toutes ses images seront supprimées de Frigate.',
      action: 'Supprimer',
    )) {
      return;
    }
    if (!mounted) return;
    final files = [for (final i in _images) i.file];
    if (files.isEmpty) return Navigator.of(context).pop();
    if (await runAction(
          context,
          () => deleteFaceImages(serverId: widget.server.id, name: _name, files: files),
          '$_name supprimé',
        ) &&
        mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _image(LibraryImage img) async {
    final act = await imageActions<_Act>(context, img.url, _name, [
      (_Act.move, Icons.drive_file_move_outline, 'Déplacer vers une autre personne'),
      (_Act.delete, Icons.delete_outline, 'Supprimer'),
    ]);
    if (!mounted || act == null) return;
    final id = widget.server.id;
    if (act == _Act.move) {
      final to = await chooseName(context, 'Déplacer vers…', widget.others.where((n) => n != _name).toList());
      if (to == null || !mounted) return;
      if (await runAction(
        context,
        () => reclassifyFace(serverId: id, name: _name, file: img.file, newName: to),
        'Déplacée vers $to',
      )) {
        await _refresh();
      }
    } else if (act == _Act.delete) {
      if (await runAction(
        context,
        () => deleteFaceImages(serverId: id, name: _name, files: [img.file]),
        'Image supprimée',
      )) {
        await _refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_name),
        actions: [
          IconButton(tooltip: 'Renommer', onPressed: _rename, icon: const Icon(Icons.edit_outlined)),
          IconButton(tooltip: 'Supprimer la personne', onPressed: _deleteAll, icon: const Icon(Icons.delete_outline)),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _upload,
        icon: const Icon(Icons.add_photo_alternate_outlined),
        label: const Text('Ajouter une photo'),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          children: [
            if (_images.isEmpty)
              const Text('Aucune image. Ajoutez une photo ou attribuez des reconnaissances récentes.'),
            ImageGrid(urls: [for (final i in _images) i.url], onTap: (i) => _image(_images[i])),
          ],
        ),
      ),
    );
  }
}
