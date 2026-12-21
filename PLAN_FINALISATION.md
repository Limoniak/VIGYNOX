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
- [x] Clé de signature créée par l'utilisateur, dans les secrets GitHub. Releases automatiques après chaque push vert sur main.
- [x] Mises à jour automatiques intégrées à l'app, depuis les releases GitHub (dépôt public). À vérifier sur un vrai appareil.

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

---

# Audit 2 : ergonomie et fonctionnalités (après essai sur téléphone)

Méthode : relecture des 25 écrans (code), captures téléphone et tablette, comparaison avec l'interface de Frigate et avec Tender. Classé par priorité dans chaque section.

## a) Bugs

- [x] Grille du direct hors ligne : vignettes vides avec une simple icône barrée. Corrigé : bandeau « Serveur injoignable » avec Réessayer, dernière image connue gardée, pastille « Pas d'image » ou « Désactivée » d'après les statistiques de Frigate.

- [x] Trouvé sur un vrai Frigate 0.18.4 (serveur de démo) : après « Marquer vu », un renommage d'export ou un changement de groupe, l'app pouvait relire l'ancien état pendant 5 s (cache nginx de Frigate). Corrigé : en-tête `X-Cache-Bypass`, comme l'interface de Frigate.
- [x] Trouvé sur un vrai Frigate 0.18.4 : une review ouverte depuis une notification paraissait toujours « non vue » (l'état est propre à chaque compte et la fiche seule ne le donne pas). Corrigé : état relu dans la liste.
- [x] Trouvé sur un vrai Frigate 0.18.4 : vue debug, ligne « Objets suivis » qui débordait avec la puce « Mouvement » et une police agrandie. Corrigé.

## b) Fonctionnalités manquantes

- [x] Grille du direct sur téléphone : une seule colonne, imposée. Avec 6 caméras ou plus, il faut beaucoup défiler. Choix 1 ou 2 colonnes.
- [x] Ordre et masquage des caméras dans la grille (réglage local) : aujourd'hui l'ordre de Frigate, impossible de cacher une caméra.
- [x] Appui long sur une vignette : actions rapides (réglages de la caméra, silence 1 h, enregistrements) sans ouvrir le direct.
- [x] Changer de caméra en glissant vers la gauche ou la droite sur la vidéo du direct (le bandeau de miniatures oblige à viser).
- [x] Réglages de l'app : thème clair, sombre ou système ; onglet ouvert au démarrage ; son du direct activé par défaut ou non ; colonnes de la grille.
- [ ] Décision de l'utilisateur : Birdseye (vue combinée de Frigate). L'accès au flux et à l'image n'est pas documenté de façon sûre ; à faire seulement si Birdseye est utilisé, en vérifiant sur son serveur.
- [x] Noms d'affichage des caméras (`friendly_name` de Frigate, versions récentes) : grille, direct, filtres, Review, Explore. Sans nom d'affichage, le nom de la caméra.
- [x] Vidéo en direct dans la grille (choix de l'utilisateur) : WebRTC muet par vignette (faible latence, comme le plein écran), repli MP4, le flux secondaire s'il existe. Coupée sur données mobiles, en arrière-plan, sur un autre onglet ou quand un écran la recouvre ; image rafraîchie dessous en secours ; interrupteur dans les préférences.
- [x] Au-delà de Tender (à vérifier : liste des fonctions de Tender non confirmée) : statistiques des 7 ou 30 derniers jours (par jour, heures les plus actives, caméras, objets) depuis Review ; écran mural (toutes les caméras en plein écran, sans mise en veille, toucher pour agrandir) depuis la grille ; « Garder les dernières minutes » (export Frigate de 1, 5 ou 15 min) depuis le menu du direct.

## c) Ergonomie et flux utilisateur

- [x] Explore : « Effacer la recherche » relançait la liste mais laissait l'ancien texte dans le champ.
- [x] Review et Explore vides : « Rien à afficher. » sans raison. Dire si des filtres sont actifs et proposer « Effacer les filtres ».
- [x] Vignettes du direct : caméra figée indiscernable. Corrigé par la pastille « Pas d'image » (Frigate ne reçoit plus d'images de la caméra), plus fiable qu'un âge d'image.
- [x] Retour haptique sur les actions qui écrivent dans Frigate (marquer vu, enregistrer, bascules), pour sentir que c'est pris en compte.

## d) Design

- [x] Bande noire au-dessus de la vidéo des caméras très larges (Reolink Duo) : jugée normale par l'utilisateur, on garde le cadre 16/9.

---

# Lot 3 : bilan concurrence (design, widgets, Android TV)

## d) Design

- [x] Bandeau de caméras du direct : miniatures plus grandes (96×54) et noms lisibles.
- [x] Onglet « Serveurs » renommé « Réglages » (il contient aussi les préférences).
- [x] Groupes et Classification : la dernière ligne n'est plus cachée par le bouton « Ajouter ».
- [x] Erreur inattendue : message clair, détail technique court.

## b) Fonctionnalités

- [x] Widget « Alertes récentes » : trois dernières alertes avec image, toucher pour ouvrir. Testé sur le Frigate de démo (côté cœur) ; affichage sur un téléphone à vérifier.
- [x] Raccourci épinglé vers le direct d'une caméra (menu ⋮ du direct).
- [x] Android TV : installable (bannière, lanceur TV, aucune fonction matérielle exigée, APK 32 bits), utilisable à la télécommande (cadre de focus sur les vignettes). Testé à 1920×1080 sur le Frigate de démo ; sur une vraie TV à vérifier.
- [x] Android TV : petites fenêtres d'alerte par-dessus l'image (8 s), autorisation depuis Réglages. Affichage sur une vraie TV à vérifier.
- [x] Android TV : configuration depuis le téléphone par QR code, secrets chiffrés de bout en bout, usage unique, cookies SSO exclus. Testé de bout en bout hors appareil (intrus refusé) ; scan sur un vrai téléphone à vérifier.

## a) Bugs trouvés pendant ce lot

- [x] Direct et clip en échec : le message d'erreur débordait avec une police agrandie (zone vidéo plus petite). Message défilable.

---

# Lot 4 : alertes réglables, télé, fausses alertes, cohérence

## a) Bugs et robustesse

- [x] « Marquer vue » depuis une notification fermait l'app.
- [x] Une panne passagère du coffre de clés Android effaçait tous les serveurs.
- [x] Fenêtre d'alerte TV large de 0 pixel, donc invisible : trouvé en l'essayant sur un vrai Android (émulateur), corrigé.
- [x] Serveur injoignable ou surveillance en panne : désormais signalé.
- [x] Base ou coffre illisible au démarrage : message clair au lieu d'un écran noir.

## b) Fonctionnalités

- [x] Règles : nom, style, son par règle, présence minimale, pause, personnes reconnues, modes, boutons, simulation.
- [x] Fenêtres d'alerte TV : vidéo en direct, caméras, taille, position, durée, opacité, bip, réveil, télécommande, essai.
- [x] Installation sur une Android TV depuis le téléphone, débogage classique ou sans fil. Débogage sans fil sur une vraie télé : à vérifier.
- [x] « Ce n'était rien » : seuil ou masque proposés d'après les vraies détections, écrits dans Frigate.

## d) Design

- [x] Réglages en sections ; mêmes états de chargement, d'erreur et de liste vide partout ; un seul thème de cartes, champs et boutons.
- [x] Champs de saisie : l'étiquette ne chevauche plus le bord, le champ choisi se voit (télécommande).
