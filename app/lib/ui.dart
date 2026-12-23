import 'package:material_ui/material_ui.dart';

import 'servers.dart' show serversChanged;
import 'src/rust/api/core.dart' show CoreError, CoreErrorKind, ServerView;
import 'sso.dart';

/// Éléments communs à tous les écrans : mêmes marges, mêmes messages, mêmes états.

/// Marge latérale des écrans de réglages.
const pagePadding = EdgeInsets.fromLTRB(16, 8, 16, 32);

String describeError(Object e) {
  if (e is! CoreError) {
    // Détail gardé, court, pour un signalement ; la phrase d'abord.
    final detail = e.toString().split('\n').first;
    return 'Une erreur inattendue s\'est produite. Réessayez.\nDétail : ${detail.length > 120 ? '${detail.substring(0, 120)}…' : detail}';
  }
  return switch (e.kind) {
    CoreErrorKind.authRequired => 'Connexion SSO requise (Pangolin).',
    CoreErrorKind.badCredentials => 'Identifiant ou mot de passe refusé.',
    CoreErrorKind.offline => 'Serveur injoignable.',
    CoreErrorKind.invalid => e.message,
    CoreErrorKind.other => e.message,
  };
}

/// Message bref en bas de l'écran ; remplace le précédent au lieu d'attendre son tour.
void say(BuildContext context, String message) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(message)));

/// Ouvre un écran ; rend ce qu'il renvoie à sa fermeture.
Future<T?> openScreen<T>(BuildContext context, Widget screen) =>
    Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => screen));

bool needsSignIn(Object? e) => e is CoreError && e.kind == CoreErrorKind.authRequired;

/// Ouvre la page Pangolin de ce serveur. Session obtenue : [onDone] relit l'écran, puis toute l'app suit.
Future<void> signIn(BuildContext context, ServerView server, {VoidCallback? onDone}) async {
  if (await openScreen<bool>(context, SsoScreen(server: server)) != true) return;
  if (context.mounted) onDone?.call();
  serversChanged.value++;
}

/// Hauteur d'une rangée de puces ou d'un sous-titre, qui suit la taille de police choisie dans Android.
double rowHeight(BuildContext context, double base) => base + MediaQuery.textScalerOf(context).scale(20) - 20;

/// Hauteur maximale d'une image en tête d'écran : la suite reste visible à l'horizontale.
double imageMaxHeight(BuildContext context) => MediaQuery.sizeOf(context).height * 0.55;

/// Image en tête d'écran, centrée et limitée en hauteur.
class FitImage extends StatelessWidget {
  const FitImage({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: imageMaxHeight(context)),
      child: child,
    ),
  );
}

/// Texte d'une seule ligne, réduit quand la place manque plutôt que coupé au milieu d'un mot.
class FitText extends StatelessWidget {
  const FitText(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text(text, style: style, maxLines: 1),
  );
}

/// Calendrier : police plafonnée, sinon les jours à deux chiffres sont coupés.
Future<DateTime?> pickDate({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  SelectableDayPredicate? selectableDayPredicate,
  String? helpText,
}) => showDatePicker(
  context: context,
  initialDate: initialDate,
  firstDate: firstDate,
  lastDate: lastDate,
  selectableDayPredicate: selectableDayPredicate,
  helpText: helpText,
  builder: (context, child) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: MediaQuery.sizeOf(context).height < 480 ? 1 : 1.3,
    child: child!,
  ),
);

/// Titre blanc des écrans vidéo, noirs dans les deux thèmes : la couleur du thème y serait illisible.
TextStyle? videoTitle(BuildContext context) =>
    Theme.of(context).appBarTheme.titleTextStyle?.copyWith(color: Colors.white);

class Loading extends StatelessWidget {
  const Loading({super.key});

  @override
  Widget build(BuildContext context) => const Center(child: CircularProgressIndicator());
}

/// Échec : le message, et toujours de quoi réessayer. Défile, pour rester lisible en police agrandie.
class ErrorView extends StatelessWidget {
  const ErrorView(this.error, {super.key, this.server, required this.onRetry});
  final Object error;

  /// Serveur concerné : session Pangolin expirée, l'écran propose de s'y reconnecter.
  final ServerView? server;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(), // tirer pour rafraîchir
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off_outlined, size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(height: 16),
          Text(describeError(error), textAlign: TextAlign.center),
          const SizedBox(height: 16),
          if (server case final server? when needsSignIn(error)) ...[
            FilledButton.icon(
              onPressed: () => signIn(context, server, onDone: onRetry),
              icon: const Icon(Icons.login),
              label: const Text('Se connecter'),
            ),
            const SizedBox(height: 8),
          ],
          FilledButton.tonal(onPressed: onRetry, child: const Text('Réessayer')),
        ],
      ),
    ),
  );
}

/// Liste vide : la raison, et « Effacer les filtres » quand des filtres la vident.
class EmptyList extends StatelessWidget {
  const EmptyList(this.message, {super.key, this.onClear});
  final String message;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 32),
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.inbox_outlined, size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(height: 16),
          Text(message, textAlign: TextAlign.center),
          if (onClear != null) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: onClear,
              icon: const Icon(Icons.filter_alt_off),
              label: const Text('Effacer les filtres'),
            ),
          ],
        ],
      ),
    ),
  );
}

/// Titre d'un groupe de cartes ou de champs.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
        child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
      ),
    );
  }
}

/// Carte de réglages : des lignes, sans séparateur, dans un cadre arrondi.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    clipBehavior: Clip.antiAlias,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    ),
  );
}

/// Ligne qui ouvre un autre écran.
class NavTile extends StatelessWidget {
  const NavTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
    this.error = false,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final bool error;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon, color: error ? Theme.of(context).colorScheme.error : null),
    title: Text(title),
    subtitle: subtitle == null
        ? null
        : Text(subtitle!, style: error ? TextStyle(color: Theme.of(context).colorScheme.error) : null),
    trailing: const Icon(Icons.chevron_right),
    onTap: onTap,
  );
}

/// App à l'écran (petite fenêtre comprise). Le service d'alertes garde l'app en vie écran éteint : les minuteries y
/// tournent encore, et ne doivent rien demander au réseau.
bool get appVisible =>
    !const [AppLifecycleState.hidden, AppLifecycleState.paused].contains(WidgetsBinding.instance.lifecycleState);

/// Ligne avec une liste de choix à droite.
class ChoiceTile<T> extends StatelessWidget {
  const ChoiceTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.value,
    required this.choices,
    required this.onChanged,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final T value;
  final Map<T, String> choices;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle!),
    trailing: DropdownButton<T>(
      value: value,
      underline: const SizedBox.shrink(),
      borderRadius: BorderRadius.circular(16),
      items: [for (final e in choices.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
      onChanged: (v) => onChanged(v as T),
    ),
  );
}

/// Valeur réglée par « − » et « + » : utilisable à la télécommande, contrairement à un curseur.
class StepTile extends StatelessWidget {
  const StepTile({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.unit,
    required this.onChanged,
  });
  final IconData icon;
  final String title;
  final int value, min, max, step;
  final String unit;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text('$value $unit'),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filledTonal(
          tooltip: '$title : moins',
          onPressed: value > min ? () => onChanged((value - step).clamp(min, max)) : null,
          icon: const Icon(Icons.remove),
        ),
        const SizedBox(width: 8),
        IconButton.filledTonal(
          tooltip: '$title : plus',
          onPressed: value < max ? () => onChanged((value + step).clamp(min, max)) : null,
          icon: const Icon(Icons.add),
        ),
      ],
    ),
  );
}

/// Bandeau d'avertissement ou de conseil.
class Notice extends StatelessWidget {
  const Notice(this.text, {super.key, this.icon = Icons.info_outline, this.error = false, this.action});
  final String text;
  final IconData icon;
  final bool error;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final fg = error ? c.onErrorContainer : c.onSecondaryContainer;
    final below = MediaQuery.textScalerOf(context).scale(10) > 13; // grande police : le bouton passe dessous
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: error ? c.errorContainer : c.secondaryContainer,
      child: ListTile(
        leading: Icon(icon, color: fg),
        title: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: fg)),
        subtitle: action == null || !below
            ? null
            : Align(
                alignment: Alignment.centerRight,
                child: Padding(padding: const EdgeInsets.only(top: 8), child: action),
              ),
        trailing: below ? null : action,
      ),
    );
  }
}
