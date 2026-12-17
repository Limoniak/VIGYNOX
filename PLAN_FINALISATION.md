# Plan de finalisation

Audit du 17 déc. 2026 : `flutter analyze`, `cargo clippy` et les tests sont propres. Le build release ne donne
qu'un avertissement, venu du plugin flutter_webrtc. Toutes les images réseau ont un `errorBuilder`.
Captures de tous les écrans (téléphone 412×915, tablette 1280×800) prises dans les tests, avec les vraies polices.

Limite : pas d'émulateur ni de téléphone ici. Le WebRTC, la lecture vidéo et les fonctions Android natives
ne sont vérifiables que sur un vrai appareil.

## a) Bugs bloquants et erreurs de build ou d'exécution

- [x] Les jours d'enregistrement ne se chargeaient jamais : le fuseau « Europe/Paris » encodé était refusé par le contrôle des chemins (corrigé dans c9d99db).
- [x] Icône de l'app : c'est encore le logo Flutter par défaut. Il faut une icône adaptative (caméra), avec une version monochrome pour Android 13+.
- [x] Texte presque illisible dans le panneau du direct : texte gris foncé sur fond noir (état vide de « Détail », liste). Le style de texte hérité vient du thème clair.
- [x] Une même review renvoyée deux fois (alertes et détections) apparaît en double dans la liste et sur la frise : dédoublonner par identifiant.
- [x] Filtre Type du direct : « Toutes » restait sans effet (un menu qui rend `null` est traité comme annulé), donc impossible de revenir à tout après avoir choisi Alertes ou Détections.

- [x] Tablette en paysage : le clip de review et le lecteur passaient en plein écran sans barre (ni retour, ni partage, ni « Review suivante »). Le plein écran est réservé au téléphone ; sur tablette, la vidéo et les détails sont côte à côte.

- [x] Pas de son sur le direct : la caméra en AAC n'a pas d'audio en WebRTC (go2rtc n'y transmet que l'Opus et le G.711) ; activer le son passe alors en MP4. Son WebRTC au volume média au lieu du mode « appel ».

- [x] Badge rouge « Direct » gênant sur la vidéo pendant la revue : remplacé par une icône dans la barre du haut.

## b) Fonctionnalités incomplètes ou manquantes

- [x] Bouton « Enregistrer » du direct, comme Tender : créer un événement manuel dans Frigate (`POST /api/events/<caméra>/<objet>/create`), puis l'arrêter (`PUT /api/events/<id>/end`). Durée plafonnée par sécurité.
- [x] Bandeau des caméras sous le direct : les miniatures ne se rafraîchissent pas après l'ouverture.
- [ ] Décision de l'utilisateur, à faire plus tard : clé de signature de release (la mécanique est prête, il manque la clé dans les secrets GitHub).
- [ ] Bloqué (dépôt privé) : vérification des mises à jour dans l'app. Elle demanderait un jeton GitHub stocké sur le téléphone ; à revoir si les releases deviennent publiques.

## c) Ergonomie et flux utilisateur

- [x] Premier lancement sans serveur : simple texte « Ajoutez un serveur dans l'onglet Serveurs ». Il faut un état vide avec une icône et un bouton qui ouvre l'ajout de serveur.
- [x] Panneau du direct, onglet Détail sans événement sous le curseur : proposer d'aller à l'événement précédent ou suivant plutôt qu'un texte seul.
- [x] Bouton « Enregistrer » : retour visible pendant l'enregistrement (pastille rouge, durée), et arrêt automatique en quittant l'écran.

## d) Design et cohérence visuelle

- [x] Charte VIGYNOX : nom de l'app, icône adaptative et icône de notification tracées depuis le logo fourni, logo sur l'accueil, le verrou et « À propos », palette de la charte à la place des couleurs du fond d'écran, déclinaisons SVG dans `branding/`.
- [x] Onglets du direct en paysage et sur tablette : les libellés se coupent en deux (« Événement / s »). Passer en icônes avec info-bulle quand la colonne est étroite, et élargir la colonne sur tablette.
- [x] Écran de démarrage : fond blanc fixe, donc un flash blanc en thème sombre. Suivre le thème.
- [x] Nettoyer le commentaire « TODO » du gabarit Flutter dans `build.gradle.kts` (l'identifiant de l'app est déjà le bon).
- [x] Barre du haut du direct surchargée (nom de la caméra tronqué en « entr… ») : Image dans l'image et le choix du flux passent dans le menu, l'indication MP4 rejoint la pastille de la vidéo.
