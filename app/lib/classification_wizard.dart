import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'actions.dart';
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart';
import 'ui.dart';

/// Assistant de création d'un modèle de classification, en trois étapes comme l'interface web de Frigate :
/// définition, zones des caméras (modèle d'état), puis tri des exemples générés par Frigate.
/// Renvoie le nom du modèle créé.
class ClassificationWizard extends StatefulWidget {
  const ClassificationWizard({super.key, required this.server, required this.existing});
  final ServerView server;
  final List<String> existing;

  @override
  State<ClassificationWizard> createState() => _WizardState();
}

const _none = 'none';
const _centered = [0.35, 0.35, 0.65, 0.65];

class _WizardState extends State<ClassificationWizard> {
  int _step = 0;
  final _name = TextEditingController();
  final _classInput = TextEditingController();
  final List<String> _classes = [];
  bool _object = false;
  String? _label;
  bool _attribute = false;
  List<CameraView>? _cameras;
  final Map<String, List<double>> _crops = {};
  // Étape 3.
  bool _generating = false, _generated = false, _creating = false;
  List<LibraryImage> _images = [];
  final Map<String, String> _assigned = {};

  @override
  void initState() {
    super.initState();
    listCameras(serverId: widget.server.id).then((c) {
      if (mounted) setState(() => _cameras = c);
    }, onError: (Object e) => _snack(describeError(e)));
  }

  @override
  void dispose() {
    _name.dispose();
    _classInput.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (mounted) say(context, msg);
  }

  ModelSpec get _spec => ModelSpec(
    name: _name.text.trim(),
    classes: List.of(_classes),
    crops: [
      for (final e in _crops.entries)
        CameraCrop(camera: e.key, x1: e.value[0], y1: e.value[1], x2: e.value[2], y2: e.value[3]),
    ],
    objectLabel: _object ? _label : null,
    attribute: _attribute,
  );

  List<String> get _labels => {for (final c in _cameras ?? <CameraView>[]) ...c.labels}.toList()..sort();

  void _addClass() {
    final c = _classInput.text.trim();
    if (c.isEmpty) return;
    setState(() {
      if (!_classes.contains(c)) _classes.add(c);
      _classInput.clear();
    });
  }

  /// Étape 1 → suivante, après validation par le cœur (mêmes règles que Frigate).
  Future<void> _next() async {
    final name = _name.text.trim();
    if (widget.existing.contains(name)) return _snack('Un modèle porte déjà ce nom');
    if (_object && _label == null) return _snack('Choisissez un objet');
    try {
      // Pour un modèle d'état, la zone n'est pas encore choisie : une zone factice suffit à valider le reste.
      final spec = _spec;
      if (!_object && spec.crops.isEmpty) {
        spec.crops.add(const CameraCrop(camera: 'x', x1: 0, y1: 0, x2: 1, y2: 1));
      }
      await checkModel(spec: spec);
    } catch (e) {
      return _snack(describeError(e));
    }
    if (mounted) setState(() => _step = _object ? 2 : 1);
  }

  Future<void> _generate() async {
    setState(() => _generating = true);
    try {
      await generateExamples(serverId: widget.server.id, spec: _spec);
      _generated = true;
      final m = await classificationModel(serverId: widget.server.id, model: _spec.name);
      if (mounted) setState(() => _images = m.recent);
      if (m.recent.isEmpty) _snack('Frigate n\'a trouvé aucun exemple pour l\'instant');
    } catch (e) {
      _snack(describeError(e));
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<void> _assign(LibraryImage img) async {
    final choice = await imageActions<String>(context, img.url, 'Classer l\'image', [
      for (final c in _classes) (c, Icons.label_outline, c),
      if (_object) (_none, Icons.block, 'Aucune classe'),
      ('', Icons.remove_circle_outline, 'Ne pas utiliser'),
    ]);
    if (choice == null) return;
    setState(() => choice.isEmpty ? _assigned.remove(img.file) : _assigned[img.file] = choice);
  }

  Future<void> _create() async {
    final images = [for (final e in _assigned.entries) ImageClass(file: e.key, category: e.value)];
    if (!_object && images.length < _images.length) {
      final ok = await confirmAction(
        context,
        'Images non classées',
        '${_images.length - images.length} image(s) non classée(s) seront supprimées.',
        action: 'Continuer',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _creating = true);
    try {
      final trained = await createClassificationModel(serverId: widget.server.id, spec: _spec, images: images);
      _snack(trained ? 'Modèle créé, entraînement lancé' : 'Modèle créé : ajoutez des exemples puis entraînez-le');
      if (mounted) Navigator.of(context).pop(_spec.name);
    } catch (e) {
      _snack(describeError(e));
      if (mounted) setState(() => _creating = false);
    }
  }

  /// Quitter après génération : les exemples restent chez Frigate sans modèle ; on propose de les effacer.
  Future<void> _leave() async {
    final ok = await confirmAction(
      context,
      'Abandonner ?',
      'Les images générées pour « ${_spec.name} » seront supprimées de Frigate.',
      action: 'Abandonner',
    );
    if (!ok || !mounted) return;
    await runAction(
      context,
      () => deleteClassificationData(serverId: widget.server.id, name: _spec.name),
      'Assistant abandonné',
    );
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_generated || _creating,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(title: Text('Nouveau modèle · étape ${_step + 1}/3')),
        body: SafeArea(
          top: false,
          child: switch (_step) {
            0 => _definition(),
            1 => _zones(),
            _ => _examples(),
          },
        ),
      ),
    );
  }

  Widget _definition() {
    final labels = _labels;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _name,
          decoration: const InputDecoration(labelText: 'Nom du modèle', helperText: 'Lettres, chiffres, _ et -'),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_-]')),
            LengthLimitingTextInputFormatter(64),
          ],
        ),
        const SizedBox(height: 16),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, icon: Icon(Icons.crop), label: FitText('État d\'une zone')),
            ButtonSegment(value: true, icon: Icon(Icons.person_search), label: FitText('Objet suivi')),
          ],
          selected: {_object},
          onSelectionChanged: (s) => setState(() => _object = s.first),
        ),
        const SizedBox(height: 8),
        Text(
          _object
              ? 'Classe un objet suivi (ex. livreur DHL ou La Poste) et l\'ajoute en sous-libellé ou en attribut.'
              : 'Classe l\'état d\'une zone d\'image (ex. portail ouvert ou fermé). Au moins deux classes.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (_object) ...[
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: _label,
            decoration: const InputDecoration(labelText: 'Objet'),
            items: [for (final l in labels) DropdownMenuItem(value: l, child: Text(l))],
            onChanged: (v) => setState(() => _label = v),
          ),
          const SizedBox(height: 16),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: FitText('Sous-libellé')),
              ButtonSegment(value: true, label: FitText('Attribut')),
            ],
            selected: {_attribute},
            onSelectionChanged: (s) => setState(() => _attribute = s.first),
          ),
        ],
        const SizedBox(height: 24),
        Text('Classes', style: Theme.of(context).textTheme.titleMedium),
        Wrap(
          spacing: 8,
          children: [
            for (final c in _classes) InputChip(label: Text(c), onDeleted: () => setState(() => _classes.remove(c))),
          ],
        ),
        TextField(
          controller: _classInput,
          decoration: InputDecoration(
            labelText: 'Ajouter une classe',
            suffixIcon: IconButton(icon: const Icon(Icons.add), onPressed: _addClass),
          ),
          onSubmitted: (_) => _addClass(),
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: _next, child: const Text('Suivant')),
      ],
    );
  }

  Widget _zones() {
    final cams = _cameras ?? [];
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Choisissez les caméras, puis faites glisser sur l\'image pour cadrer la zone à classer.'),
        for (final c in cams) ...[
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(c.name),
            value: _crops.containsKey(c.name),
            onChanged: (v) => setState(() => v! ? _crops[c.name] = List.of(_centered) : _crops.remove(c.name)),
          ),
          if (_crops[c.name] case final crop?)
            _CropEditor(
              url: snapshotUrl(serverId: widget.server.id, camera: c.name, height: 540),
              crop: crop,
              onChanged: (r) => setState(() => _crops[c.name] = r),
            ),
        ],
        const SizedBox(height: 24),
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton(onPressed: () => setState(() => _step = 0), child: const Text('Retour')),
            FilledButton(
              onPressed: _crops.isEmpty ? null : () => setState(() => _step = 2),
              child: const Text('Suivant'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _examples() {
    final text = Theme.of(context).textTheme;
    final counts = {for (final c in _classes) c: _assigned.values.where((v) => v == c).length};
    final canCreate = _object ? true : counts.values.every((n) => n > 0);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (!_generated) ...[
          Text(
            _object
                ? 'Frigate va extraire des images récentes de « $_label ».'
                : 'Frigate va extraire des images des zones choisies dans les enregistrements.',
          ),
          const SizedBox(height: 16),
          if (_generating) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            const Text('Génération en cours… cela peut prendre une minute.'),
          ] else
            OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton(onPressed: () => setState(() => _step = _object ? 0 : 1), child: const Text('Retour')),
                FilledButton.icon(
                  onPressed: _generate,
                  icon: const Icon(Icons.auto_awesome),
                  label: const Text('Générer les exemples'),
                ),
              ],
            ),
        ] else ...[
          Text('Touchez chaque image pour la classer.', style: text.bodyMedium),
          Wrap(spacing: 8, children: [for (final e in counts.entries) Chip(label: Text('${e.key} : ${e.value}'))]),
          const SizedBox(height: 8),
          ImageGrid(
            urls: [for (final i in _images) i.url],
            captions: [for (final i in _images) _assigned[i.file] ?? '—'],
            onTap: (i) => _assign(_images[i]),
          ),
          const SizedBox(height: 16),
          if (!canCreate)
            Text(
              'Chaque classe doit avoir au moins une image pour entraîner un modèle d\'état.',
              style: text.bodySmall,
            ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _creating ? null : _create,
            icon: _creating
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.check),
            label: Text(canCreate ? 'Créer le modèle' : 'Créer sans entraîner'),
          ),
        ],
      ],
    );
  }
}

/// Image de la caméra avec un cadre à tracer du doigt. Coordonnées de 0 à 1 (image en BoxFit.fill).
class _CropEditor extends StatefulWidget {
  const _CropEditor({required this.url, required this.crop, required this.onChanged});
  final String url;
  final List<double> crop;
  final ValueChanged<List<double>> onChanged;

  @override
  State<_CropEditor> createState() => _CropEditorState();
}

class _CropEditorState extends State<_CropEditor> {
  Offset? _start;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: LayoutBuilder(
          builder: (context, box) {
            Offset norm(Offset p) =>
                Offset((p.dx / box.maxWidth).clamp(0.0, 1.0), (p.dy / box.maxHeight).clamp(0.0, 1.0));
            return GestureDetector(
              onPanStart: (d) => _start = norm(d.localPosition),
              onPanUpdate: (d) {
                final a = _start!, b = norm(d.localPosition);
                // Cadre minimal de 5 % pour rester valide (x1 < x2, y1 < y2).
                if ((a.dx - b.dx).abs() < 0.05 || (a.dy - b.dy).abs() < 0.05) return;
                widget.onChanged([
                  a.dx < b.dx ? a.dx : b.dx,
                  a.dy < b.dy ? a.dy : b.dy,
                  a.dx < b.dx ? b.dx : a.dx,
                  a.dy < b.dy ? b.dy : a.dy,
                ]);
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.network(
                    widget.url,
                    fit: BoxFit.fill,
                    errorBuilder: (_, _, _) => ColoredBox(color: colors.surfaceContainerHighest),
                  ),
                  CustomPaint(painter: _CropPainter(widget.crop, colors.primary)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.crop, this.color);
  final List<double> crop;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTRB(crop[0] * size.width, crop[1] * size.height, crop[2] * size.width, crop[3] * size.height);
    final shade = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(r);
    canvas.drawPath(shade, Paint()..color = Colors.black45);
    canvas.drawRect(
      r,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.crop != crop || old.color != color;
}
