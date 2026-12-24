# Toutes les fonctions

[← Retour au README](../README.md)

Les écritures dans Frigate (marquer vu, bascules, exports, configuration…) passent par les droits du compte utilisé :
un compte « viewer » reste presque partout en lecture. Les objets et les sons sont nommés en français à l'affichage
(« personne », « voiture », « colis »…) ; les filtres et les règles gardent les noms de Frigate.

## 🎥 Live

**La grille**
- Vidéo directe : WebRTC muet, repli MP4, flux secondaire s'il existe. Images rafraîchies sur données mobiles ou si le flux échoue.
- Une ou deux caméras par ligne sur téléphone, ordre et caméras masquées au choix (« Organiser la grille »).
- Objets en mouvement à l'instant sur chaque vignette, états « Pas d'image » et « Désactivée », bandeau si le serveur est injoignable.
- Appui long sur une vignette : réglages, enregistrements, capture, une heure de silence.
- Groupes de caméras Frigate : création, modification, suppression.
- Écran mural : toutes les caméras en plein écran, sans mise en veille, pour une tablette en moniteur.

**Le direct d'une caméra**
- WebRTC, repli MP4 (aussi quand l'appareil reçoit le flux sans savoir le décoder). Une caméra en AAC n'a pas de son en WebRTC : activer le son passe le direct en MP4.
- Direct coupé ou image figée : l'écran le dit et relance tout seul toutes les 10 s. Session expirée : bouton « Se connecter ».
- Choix du flux, zoom jusqu'à ×8 (pincer ou double toucher), glisser pour passer à la caméra voisine.
- Téléphone à l'horizontale : la vidéo seule, en direct comme dans les clips ; toucher l'écran ramène les commandes. Tablette : la chronologie reste à droite.
- Commandes PTZ et presets, interphone, vue debug (calques Frigate et objets suivis).
- Réglages de la caméra : détection, enregistrement, captures, audio, alertes, suivi PTZ.
- « Enregistrer » crée un événement manuel (30 min au plus, arrêté en quittant l'écran).
- « Garder les dernières minutes » : export Frigate de 1, 5 ou 15 min.

**La chronologie**
- Les 12 dernières heures, ou un jour enregistré choisi au calendrier : mouvement, alertes, durée des événements.
- Le curseur reste au milieu et la frise défile dessous ; tout en haut, on revient au direct.
- Zoom de 1 à 16 pixels par minute ; toucher un instant ou un événement y va.
- Onglets Événements, Chronologie et Détail, avec filtres par type, objet et zone.

## 🚨 Review

- Alertes et détections par jour ; badge des alertes non vues des dernières 24 h.
- Filtres caméra, objet, zone, date, non vues.
- Clip avec résumé GenAI et objets suivis (score, zones), « Review suivante » pour enchaîner.
- Marquer vu ou non vu, tout marquer vu, exporter, supprimer.
- Statistiques des 7 ou 30 derniers jours, calculées sur le téléphone.
- Vue Mouvement : toutes les caméras au même instant, lecture ×4 à ×16, recherche de mouvement dans une zone.

## 🔎 Explore

- Objets suivis par caméra, objet et date ; parcours de l'objet avec l'image de chaque étape.
- Recherche sémantique (si elle est activée dans Frigate) et objets semblables.
- Clip, suppression, description IA (modifier, régénérer), sous-libellé.
- Exports : lecture, renommage, suppression, dossiers.
- Visages : récents à trier, personnes, photo depuis le téléphone, renommer, déplacer, supprimer.
- Classification : assistant de création de modèle, images récentes, catégories, entraînement.
- Chat avec l'IA de Frigate : accord demandé avant toute action.

## 🩺 Santé

- Version, caméras hors ligne, détecteurs, stockage, mise à jour disponible.
- Courbes des 20 dernières minutes et place prise par chaque caméra (compte admin).
- Journaux de Frigate, go2rtc et nginx : 500 dernières lignes, filtre (compte admin).
- Éditeur de la configuration YAML, validée par Frigate, et redémarrage avec confirmation (compte admin).

## ⚙️ Réglages

- Au premier serveur ajouté, l'app propose une seule fois de recevoir les alertes.
- Serveurs, thème, onglet à l'ouverture, vidéo dans la grille, son du direct.
- Notifications, règles, mode, silences en cours, état de la surveillance.
- Verrou de l'app (empreinte, visage ou code), mises à jour automatiques.

## 🔔 Alertes et fausses alertes

**Règles** (Réglages › Règles de notification) : caméras, objets, zones, score, horaires, présence minimale, pause entre
deux alertes, personnes reconnues ignorées, modes Maison / Absent / Nuit, style urgent, normal ou silencieux, son propre
à chaque règle, boutons au choix. « Simuler une alerte » dit quelle règle s'applique, ou pourquoi aucune.

**Image de l'alerte**, au choix pour chaque règle : autour de l'action (cadrage de Frigate, par défaut), zoom sur l'objet détecté,
image entière, image entière avec l'objet encadré, ou aucune. S'il y a plusieurs objets, celui que la règle surveille passe d'abord.
Même image sur la montre et dans la fenêtre d'alerte TV. Image de l'objet indisponible : celle de l'alerte la remplace.
Caméra très large (Reolink Duo) ou image haute : pas de bande noire. La fenêtre TV prend la forme de l'image, et la
notification remplit les côtés restants avec l'image floutée.

**Montre Wear OS** (Règles de notification › Montre) : Android y recopie les alertes et leur image, sans app à installer sur la
montre. Au choix : toutes les alertes, les urgentes seulement ou aucune, et des boutons différents de ceux du téléphone.

**Modes** : la règle ne vaut que dans les modes choisis (tous au départ). Le mode se change dans Réglages, ou tout seul avec
« Nuit automatique » : Maison devient Nuit aux heures choisies, Absent ne change pas.

**« Ce n'était rien »** (notification, ou ⋮ d'un clip) note la fausse alerte. Réglages › « Réduire les fausses alertes » propose alors,
d'après vos vraies détections récentes :
- un **seuil** juste au-dessus du pire faux, si au plus 20 % des vraies détections auraient été perdues ;
- un **masque d'objet** quand les faux reviennent au même endroit.

Rien n'est changé sans confirmation ; le réglage est écrit dans Frigate et appliqué sans redémarrage (compte admin).

## 📱 Android

- **Verrou** : demandé au lancement et après une minute en arrière-plan ; aperçu masqué dans les apps récentes (Android 13+).
- **Tablette et pliable** : barre de navigation latérale dès 600 dp de large.
- **Paysage** : onglets, filtres et chronologie passent à droite de la vidéo ; commandes PTZ ouvertes, la vidéo seule.
- **Changer de caméra** en plein écran : touchez son nom dans la barre du haut.
- **Image dans l'image** : le direct continue en petite fenêtre (bouton, ou en quittant l'app).
- **Raccourcis du lanceur** : appui long sur l'icône → « Live » ou « Alertes ».
- **Batterie en veille** (Réglages › « Alertes en veille ») : alertes immédiates par une connexion permanente, ou lues toutes les 1 ou
  5 min quand l'écran est éteint et le téléphone non branché. Frigate envoie toute son activité à chaque connexion ouverte : la lecture
  espacée laisse la radio dormir. Écran allumé ou en charge, les alertes restent immédiates. Aucune n'est perdue, seulement retardée.
- **Alertes par Google** (même réglage, facultatif) : écran éteint, l'app se déconnecte ; Frigate prévient Google (Web Push, comme pour un
  navigateur), qui réveille le téléphone, et l'app lit l'alerte directement dans Frigate. Ni compte Firebase, ni serveur intermédiaire.
  Google voit quand une alerte arrive, jamais son contenu : la clé qui le déchiffrerait est jetée à l'inscription.
  - Dans Frigate : notifications activées pour toutes les caméras, avec une adresse e-mail (transmise à Google), et un redémarrage après
    l'inscription, car Frigate 0.18 ne lit les nouveaux appareils qu'à son démarrage. L'écran « Alertes par Google » le propose.
  - Tant qu'aucun réveil n'est réellement arrivé, ou si une alerte arrive sans réveil, les alertes sont lues chaque minute.
  - Frigate n'envoie que les alertes, pas les détections ni les alertes très rapprochées : lecture de secours toutes les 15 min environ.
  - Un essai sans réveil affiche sa cause : compte absent des utilisateurs de Frigate (il répond « enregistré » sans rien garder), compte
    non administrateur, Frigate pas redémarré, ou échec d'envoi lu dans son journal.
  - Il faut les services Google Play. Pas proposé sur Android TV, toujours branchée.
- Écran éteint ou autre app : direct, micro et rafraîchissements s'arrêtent, et reprennent au retour.
- **Batterie** : si Android optimise l'app, l'onglet Réglages propose de l'exclure (certains constructeurs coupent sinon les alertes).
- **Caméra hors ligne** : notification quand une caméra activée ne transmet plus d'image (une fois par heure au plus ; canal « Caméras hors ligne », à couper dans les réglages Android). Pas d'alerte pour une caméra déjà hors ligne à la connexion.
- **Marquer vue** depuis la notification : la review est marquée vue dans Frigate sans ouvrir l'app.
- **Silence d'une caméra** : bouton « Silence 1 h » dans la notification, ou depuis le direct ; silences en cours
  listés (et annulables) dans Réglages. Local au téléphone : Frigate continue d'enregistrer et de détecter.
- **Partager / Enregistrer** : capture du direct (pleine définition), capture et clip d'un objet suivi, vidéo d'une review terminée, exports ;
  galerie (dossier Frigate) sur Android 10+, sans permission.
- **Tuile Réglages rapides** « Alertes Frigate » : pause ou reprise de la surveillance.
- **Widget** : dernière image d'une caméra et alertes du jour ; toucher pour ouvrir le direct, bouton pour rafraîchir.
  Rafraîchi toutes les 30 min et à chaque alerte. Caméra choisie depuis le direct (⋮ › Widget sur l'écran d'accueil).
  Verrou actif : l'image n'est pas affichée.
- **Widget « Alertes récentes »** : les trois dernières alertes avec leur image ; toucher une ligne ouvre l'alerte. Images masquées si le verrou est actif.
- **Raccourci vers un direct** : menu ⋮ du direct › « Raccourci vers ce direct » ; une icône de l'écran d'accueil ouvre cette caméra.

## 📺 Android TV

Installable (APK `armeabi-v7a` pour la plupart des TV, `arm64-v8a` sinon), dans le lanceur des TV,
tout se pilote à la télécommande (flèches, OK, retour ; cadre bleu sur l'élément choisi). Sans micro ni widgets.

- **Installer depuis le téléphone** : Réglages › « Installer sur une télé ». L'app cherche les télés du réseau, se connecte
  au débogage Android (port 5555, ou sans fil avec le code à 6 chiffres), télécharge la release adaptée,
  l'installe et accorde les droits de fenêtre et de mise à jour. À activer d'abord sur la télé : Options pour
  les développeurs › Débogage USB. À couper ensuite. Testé sur un émulateur Android 10 ; menus variables selon la marque.
- **Direct** : la vidéo en plein écran ; les commandes s'effacent après 6 s, une touche les ramène. Gauche et droite se
  déplacent dans le temps (30 s par appui, de plus en plus vite touche maintenue), OK met en pause, bas donne
  Précédent, Suivant, Événements et Direct. 12 dernières heures ; plus loin avec le calendrier.
- **Fenêtres d'alerte** : par-dessus l'app regardée, sans l'interrompre. Réglages › « Fenêtres d'alerte » : caméras,
  vidéo en direct, image de l'alerte ou texte seul, taille (15 à 100 %), neuf positions, durée, opacité, bip, réveil de l'écran,
  boutons à la télécommande (Caméra, Revoir, Silence 30 min ; Retour ferme), autre fenêtre pour les alertes urgentes, qu'une
  alerte normale ne remplace pas. « Voir la fenêtre maintenant » et « Simuler une vraie alerte » pour essayer.
  Si rien ne s'affiche, l'essai dit pourquoi (autorisation Android, fenêtres désactivées, caméra non choisie, règle silencieuse) et
  mène au réglage.
  Si la TV ne propose pas l'autorisation : `adb shell appops set io.github.limoniak.vigynox SYSTEM_ALERT_WINDOW allow`.
- **Configurer depuis le téléphone** : sur la TV, « Configurer depuis mon téléphone » (accueil) ou l'icône téléphone
  de Réglages affiche un QR code. Sur le téléphone : Réglages › ⋮ du serveur › « Envoyer vers une télé », scan, confirmation.
  Le serveur arrive sur la TV avec ses identifiants (mot de passe, jeton Pangolin, certificat client),
  chiffrés de bout en bout (AES-256-GCM, clé de 256 bits affichée seulement dans le QR code). Usage unique, 5 min.
  Les cookies SSO ne sont pas envoyés : la TV se connecte elle-même. Le téléphone n'envoie qu'à une adresse
  du réseau local (ou 100.64.0.0/10, Tailscale). Scanner intégré, sans services
  Google Play ; l'appareil photo n'est demandé qu'au premier scan.
- **Saisie à la télécommande** : les flèches passent d'un champ à l'autre, OK ouvre le clavier.
  Curseurs : gauche et droite règlent, haut et bas passent à la suite. Une liste longue défile au lieu de bloquer.
