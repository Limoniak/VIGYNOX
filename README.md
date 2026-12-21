# VIGYNOX

VIGYNOX (dépôt frigate-mobile) : client mobile pour Frigate NVR (0.18 / 0.19) : live, review, explore, notifications locales, santé.
Les écritures dans Frigate (marquer vu, bascules, exports, configuration…) passent par les droits du compte
utilisé ; un compte viewer reste en lecture.

Identité visuelle : logo, symbole et icône vectorisés depuis la charte dans `branding/` (SVG couleur, clair et monochrome) ;
palette Deep Navy #101827, Electric Blue #3185F5, Soft White #F4F6FA appliquée au thème de l'app.

## Contenu

| Dossier | Rôle |
|---|---|
| `crates/frigate-core` | Cœur Rust : réseau local/distant, Pangolin, mTLS, notifications, proxy média |
| `app/` | Application Flutter (Material You) et pont Rust `app/rust` |
| `docs/` | Page du projet (GitHub Pages) : https://limoniak.github.io/frigate-mobile/ |

## Écrans

| Onglet | Contenu |
|---|---|
| Live | Sous la vidéo, miniatures des autres caméras pour y passer d'un toucher, puis onglets Événements (miniature de chaque événement, celui en lecture en surbrillance) / Chronologie / Détail et filtres Type, Objets, Zones. Chronologie verticale des 12 dernières heures (ou d'un jour enregistré choisi au calendrier) : barres de mouvement centrées, du jaune à l'orange selon l'intensité, badge de l'objet à chaque alerte ou détection (événements rapprochés : un badge avec leur nombre), durée des événements en surbrillance, le plus récent en haut, zoom de 1 à 16 pixels par minute. Comme Tender, le curseur reste fixe au milieu et la frise défile dessous : la faire défiler revoit l'instant arrivé sous le curseur (sans recharger la vidéo si le clip le contient), la remonter tout en haut revient au direct ; toucher un instant ou un événement y va aussi ; sans événement sous le curseur, l'onglet Détail propose l'événement précédent et le suivant ; la frise suit la lecture ; pendant la revue, icône rouge « Retour au direct » dans la barre du haut (rien de plus sur la vidéo). Bouton « Enregistrer » : événement manuel dans Frigate (30 min au plus, arrêté en quittant l'écran), durée affichée sur la vidéo. Sur la vidéo, « Direct » (« Direct · MP4 » en repli) ou le jour et l'heure lus, avec les objets présents ; sous le nom de la caméra, le serveur. Grille en vidéo directe (WebRTC muet, repli MP4, flux secondaire s'il existe ; images rafraîchies sur données mobiles ou si le flux échoue), d'une ou deux caméras par ligne sur téléphone, ordre et caméras masquées au choix (« Organiser la grille »), appui long sur une vignette pour les réglages, les enregistrements, une capture ou une heure de silence ; glisser sur la vidéo du direct pour passer à la caméra voisine ; écran mural (toutes les caméras en plein écran sans défilement, l'écran ne s'éteint pas, toucher une caméra pour l'agrandir ; pour une tablette en moniteur) ; « Garder les dernières minutes » dans le menu du direct (export Frigate de 1, 5 ou 15 min) ; état « Pas d'image » ou « Désactivée » et bandeau si le serveur est injoignable. Dernière image de chaque caméra (toutes les 10 s, 30 s sur données mobiles), objets en mouvement à l'instant sur chaque vignette (personne, voiture… ; objets immobiles exclus), groupes de caméras Frigate (création, modification, suppression) ; choix du flux (principal, secondaire…) ; direct en WebRTC, repli MP4 (son au volume média ; caméra en AAC, que le WebRTC ne transporte pas : activer le son passe le direct en MP4), zoom (pincer ou double toucher, jusqu'à ×8) ; enregistrements par jour et par heure, avec une chronologie sous la vidéo (barres de mouvement, alertes en rouge, détections en orange ; toucher ou glisser pour s'y déplacer) ; réglages de la caméra (détection, enregistrement, captures, audio, alertes, suivi PTZ), commandes PTZ et presets, interphone ; vue debug (calques Frigate, objets suivis en direct) |
| Review | Alertes et détections par jour ; badge des alertes non vues des dernières 24 h sur l'onglet ; filtres caméra, objet, zone, date, non vues ; clip HLS avec résumé GenAI et objets suivis (score, zones), bouton « Review suivante » pour enchaîner ; marquer vu / non vu, tout marquer vu, exporter, supprimer ; statistiques des 7 ou 30 derniers jours (alertes et détections par jour, heures les plus actives, caméras et objets les plus fréquents ; calculées sur le téléphone) ; vue Mouvement (image de chaque caméra au même instant, frise d'activité, lecture ×4 à ×16, mouvement suivant / précédent) et recherche de mouvement dans une zone |
| Explore | Objets suivis par caméra, par objet et jusqu'à une date, parcours de l'objet (détecté, zones, immobile, sorti, avec l'image de chaque étape), recherche sémantique, objets semblables, clip, suppression, description IA (modifier, régénérer), sous-libellé ; exports Frigate (lecture, renommage, suppression, dossiers) ; visages (récents à trier, personnes, photo depuis le téléphone, renommer, déplacer, supprimer) ; classification (assistant de création de modèle d'état ou d'objet, images récentes, catégories, entraînement) ; chat avec l'IA de Frigate (accord demandé avant toute action) |
| Santé | Version, caméras hors ligne, détecteurs, stockage, mise à jour disponible ; courbes des 20 dernières minutes (processeur, mémoire, inférence) et place prise par chaque caméra (compte admin) ; journaux de Frigate, go2rtc et nginx (500 dernières lignes, filtre, erreurs en couleur ; compte admin) ; redémarrage de Frigate (avec confirmation) ; éditeur du fichier de configuration YAML (validé par Frigate, enregistrer ou enregistrer et redémarrer) |
| Réglages | Au premier lancement, un écran d'accueil propose d'ajouter le serveur. Serveurs, préférences (thème clair, sombre ou système ; onglet à l'ouverture ; son du direct activé ou non), état de la surveillance, notifications et leurs règles (mise en pause d'une règle sans la supprimer) ; verrou de l'app (empreinte, visage ou code) |

Objets et sons nommés en français à l'affichage et dans les notifications (« personne », « voiture », « colis »…) ; les filtres et les règles gardent les noms de Frigate.

Android :
- **Verrou** : demandé au lancement et après une minute en arrière-plan ; aperçu masqué dans les apps récentes (Android 13+).
- **Tablette et pliable** : barre de navigation latérale dès 600 dp de large.
- **Paysage** : onglets, filtres et chronologie passent à droite de la vidéo ; commandes PTZ ouvertes, la vidéo seule.
- **Changer de caméra** en plein écran : touchez son nom dans la barre du haut.
- **Image dans l'image** : le direct continue en petite fenêtre (bouton, ou en quittant l'app).
- **Raccourcis du lanceur** : appui long sur l'icône → « Live » ou « Alertes ».
- **Batterie** : si Android optimise l'app, l'onglet Réglages propose de l'exclure (certains constructeurs coupent sinon les alertes).
- **Caméra hors ligne** : notification quand une caméra activée ne transmet plus d'image (une fois par heure au plus ; canal « Caméras hors ligne », à couper dans les réglages Android). Pas d'alerte pour une caméra déjà hors ligne à la connexion.
- **Marquer vue** depuis la notification : la review est marquée vue dans Frigate sans ouvrir l'app ;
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
- **Android TV** : installable (APK `armeabi-v7a` pour la plupart des TV, `arm64-v8a` sinon), dans le lanceur des TV,
  tout se pilote à la télécommande (flèches, OK, retour ; cadre bleu sur l'élément choisi). Sans micro ni widgets.
  - **Installer depuis le téléphone** : Réglages › « Installer sur une télé ». L'app cherche les télés du réseau, se connecte
    au débogage Android (port 5555, ou sans fil avec le code à 6 chiffres), télécharge la release adaptée, vérifie sa somme
    SHA-256, l'installe et accorde les droits de fenêtre et de mise à jour. À activer d'abord sur la télé : Options pour
    les développeurs › Débogage USB. À couper ensuite. Testé sur un émulateur Android 10 ; menus variables selon la marque.
  - **Fenêtres d'alerte** : par-dessus l'app regardée, sans l'interrompre. Réglages › « Fenêtres d'alerte » : caméras,
    vidéo en direct, image ou texte seul, taille (15 à 100 %), neuf positions, durée, opacité, bip, réveil de l'écran,
    télécommande (OK ouvre la caméra, Retour ferme). « Voir la fenêtre maintenant » et « Simuler une vraie alerte » pour essayer.
    Si la TV ne propose pas l'autorisation : `adb shell appops set io.github.limoniak.frigatemobile SYSTEM_ALERT_WINDOW allow`.
  - **Configurer depuis le téléphone** : sur la TV, « Configurer depuis mon téléphone » (accueil) ou l'icône téléphone
    de Réglages affiche un QR code. Sur le téléphone : Réglages › ⋮ du serveur › « Envoyer vers une télé », scan, confirmation.
    Le serveur arrive sur la TV avec ses identifiants (mot de passe, jeton Pangolin, certificat client),
    chiffrés de bout en bout (AES-256-GCM, clé de 256 bits affichée seulement dans le QR code). Usage unique, 5 min.
    Les cookies SSO ne sont pas envoyés : la TV se connecte elle-même. Le téléphone n'envoie qu'à une adresse
    du réseau local (ou 100.64.0.0/10, Tailscale). Scanner des services Google Play, sans permission caméra.

## Alertes et fausses alertes

**Règles** (Réglages › Règles de notification) : caméras, objets, zones, score, horaires, présence minimale, pause entre
deux alertes, personnes reconnues ignorées, modes Maison / Absent / Nuit, style urgent, normal ou silencieux, son propre
à chaque règle, boutons au choix. « Simuler une alerte » dit quelle règle s'applique, ou pourquoi aucune.

**« Ce n'était rien »** (notification, ou ⋮ d'un clip) note la fausse alerte. Réglages › « Réduire les fausses alertes » propose alors,
d'après vos vraies détections récentes :
- un **seuil** juste au-dessus du pire faux, si au plus 20 % des vraies détections auraient été perdues ;
- un **masque d'objet** quand les faux reviennent au même endroit.

Rien n'est changé sans confirmation ; le réglage est écrit dans Frigate et appliqué sans redémarrage (compte admin).

## Accès distant

Accès distant : jeton Pangolin en en-têtes, ou connexion SSO dans une WebView (bouton
« Connexion SSO Pangolin » du serveur, ou notification « Reconnexion requise »).
Certificat client (mTLS) en PEM, si le proxy l'exige.

## Tester

```bash
cargo test
cargo clippy --all-targets
cargo build -p rust_lib_frigate_mobile && (cd app && flutter test)   # dont le pont Dart ↔ Rust
```

Contre un vrai Frigate (Docker) : `tools/frigate-demo/start.sh` démarre un Frigate de démo (3 caméras en boucle,
détection CPU, compte admin et compte viewer « lecteur », mots de passe générés dans `tools/frigate-demo/work/`,
jamais affichés) et affiche les variables à exporter. Puis :

```bash
(cd app && flutter test test/native/real_server_test.dart test/native/real_app_test.dart)
```

```bash
cargo test -p frigate-core real_frigate_alert -- --ignored   # attend une nouvelle alerte (au plus 3 min)
```

`real_frigate_camera_offline_is_reported` demande en plus `FRIGATE_DEMO_OFFLINE=<caméra>` et de couper cette caméra
plus d'une minute après le début du test (renommer sa vidéo dans `work/storage/samples`).

APK (Flutter, SDK et NDK Android installés) :

```bash
cd app && flutter build apk --release --split-per-abi   # un APK par architecture ; téléphone : arm64-v8a
```

## Publier et mettre à jour automatiquement

Après chaque push sur `main` dont les tests passent, `.github/workflows/release.yml` publie une release
`v0.1.<n>` avec deux APK signés : `arm64-v8a` (téléphones) et `armeabi-v7a` (la plupart des TV), avec leur SHA-256.
Le numéro de build augmente à chaque release, sinon Android refuse la mise à jour.
Sans clé de signature dans les secrets, rien n'est publié (avertissement dans la CI).

Clé de signature, une seule fois, sur ton ordinateur (Java 17+, `openssl`, `gh auth login` fait) :

```bash
tools/signing/creer-cle.sh
```

Sous Windows, dans PowerShell, puis rouvrir une fenêtre après les installations :

```powershell
winget install -e --id Git.Git
winget install -e --id GitHub.cli
winget install -e --id EclipseAdoptium.Temurin.17.JDK
```

```powershell
gh auth login
```

Puis dans **Git Bash** (menu Démarrer), pas dans PowerShell :

```bash
gh repo clone Limoniak/frigate-mobile && cd frigate-mobile && tools/signing/creer-cle.sh
```

Le script crée la clé avec un mot de passe aléatoire, remplit les quatre secrets `ANDROID_*` du dépôt
et garde une copie dans `~/vigynox-signature` (`vigynox.jks`, `mot-de-passe.txt`).

:::warning
Range ce dossier dans ton gestionnaire de mots de passe, puis efface-le du disque. Clé perdue : plus aucune mise à jour
possible, il faudrait désinstaller l'app partout. Le script refuse d'écraser une clé existante.
:::

L'app se met à jour toute seule depuis ces releases, sur le téléphone et la TV (`Updater.kt`) :

- Recherche deux fois par jour, hors données mobiles ; installation quand l'app n'est pas à l'écran.
  Réglages › « Mises à jour automatiques » vérifie tout de suite.
- [ ] À faire une fois par appareil : Réglages › « Activer les mises à jour automatiques », puis autoriser VIGYNOX à
  installer des applis. TV sans cet écran : `adb shell appops set io.github.limoniak.frigatemobile REQUEST_INSTALL_PACKAGES allow`.
- Android 12 et plus : sans confirmation. Avant : une notification demande de confirmer.
- Android refuse tout APK signé avec une autre clé ou de version inférieure.

Premier passage à la clé de release : désinstaller une fois l'app installée à la main (signature différente).
Sur le téléphone, les serveurs sont à ressaisir ; sur la TV, « Configurer depuis mon téléphone » suffit ensuite.
En local, `app/android/key.properties` (ignoré par git) active la même clé.

## Secrets

Mots de passe, en-têtes Pangolin et cookies SSO sont chiffrés (AES-256-GCM) dans la base SQLite par le core.
La clé de chiffrement est elle-même chiffrée par une clé du Keystore Android, non exportable.
La base et la clé sont exclues des sauvegardes : après une restauration, les serveurs sont à ressaisir.

## Notifications

Diagnostic : l'onglet Réglages affiche l'état de la connexion en direct de chaque serveur, et les
journaux du core vont dans logcat (`adb logcat -s frigate`).

Interrupteur « Notifications » dans l'onglet Réglages. Il démarre un service Android au premier plan
(`specialUse`) qui garde le WebSocket de Frigate ouvert et affiche les alertes, sans serveur push.
Il redémarre seul après un reboot ou une mise à jour. Règle par défaut : toutes les alertes de tous les serveurs.
Toucher une notification ouvre l'onglet Review ; le bouton « Ouvrir le clip » lance la vidéo.

## Points vérifiés dans le code source de Frigate (branche dev, déc. 2026)

- WebSocket `/ws` : `{"topic": "reviews", "payload": "<JSON encodé>"}`, types `new` / `update` / `end` / `genai`.
- Résumé GenAI : `after.data.metadata.title` et `shortSummary`.
- Les URL locale et distante sont en HTTPS ; seule la locale peut être épinglée (certificat auto-signé de Frigate).
- Login : `POST /api/login {"user","password"}` → cookie JWT ; Frigate rafraîchit ce cookie seul.
- Un client sans en-tête `Origin` est traité comme client natif (pas de contrôle cross-origin).
- WebRTC : `POST /api/go2rtc/webrtc?src=<flux>` ; MSE : `/live/mse/api/ws?src=<flux>`.
- VOD : `/vod/event/<id>/master.m3u8`, `/vod/<cam>/start/<t>/end/<t>/master.m3u8`.
- Pas de route `stream.mp4` : le repli live est un pont MSE → MP4 fragmenté dans le proxy local.
- Review : filtres `cameras`, `labels`, `zones`, `reviewed=0`, `after`, `before` ; champ `has_been_reviewed`.
- Objets suivis : `/api/events`, `/api/event_ids?ids=`, `/api/events/search` (`search_type` thumbnail, description, similarity).
- Enregistrements : `/api/<cam>/recordings/summary?timezone=<IANA>` → jours `AAAA-MM-JJ`, heures `HH`.
- Exports : `/api/exports`, vidéo servie sous `/exports/`.
- Pilotage (toujours à la demande, jamais automatique) :
  - WebSocket `/ws`, `{"topic": "<cam>/<cmd>/set", "payload": "ON|OFF"}` (detect, recordings, snapshots, audio,
    enabled, review_alerts, review_detections, ptz_autotracker) ; `<cam>/ptz` (`MOVE_*`, `ZOOM_*`, `STOP`,
    `preset_<nom>`) ; `restart`. État lu dans `camera_activity` après `onConnect`.
  - Une seule connexion de commande par serveur, sous verrou : l'ordre des commandes PTZ est garanti.
  - REST : `POST /api/reviews/viewed`, `POST /api/reviews/delete`, `DELETE /api/events/<id>`,
    `POST /api/export/<cam>/start/<t>/end/<t>`, `PATCH /api/export/<id>/rename`, `POST /api/exports/delete`.
  - Frigate réserve la plupart de ces actions au rôle admin : un compte viewer reçoit un message clair (403).
- Mouvement : `/api/review/activity/motion?after&before&scale` (`{start_time, motion 0–100, camera}`),
  image à un instant `/api/<cam>/recordings/<t>/snapshot.jpg`, recherche `POST /api/<cam>/search/motion` puis
  `GET …/search/motion/<job>` (zone en points normalisés 0–1).
- Debug : `/api/<cam>/latest.webp?bbox=1&zones=1&mask=1&motion=1&regions=1&paths=1&timestamp=1`.
- Visages : `/api/faces` (dossier `train` = récents, fichiers `<event>-<horodatage>-<nom>-<score>.webp`),
  `faces/train/<nom>/classify`, `faces/<nom>/delete|reclassify|rename|create|register`, `faces/reprocess` ;
  images sous `/clips/faces/`.
- Classification : modèles de `classification.custom`, `/api/classification/<modèle>/dataset|train`,
  `dataset/categorize`, `train/delete`, `dataset/<catégorie>/delete|reclassify` ; images sous `/clips/<modèle>/`.
- Descriptions IA : `POST /api/events/<id>/description`, `PUT …/description/regenerate?source=thumbnails|snapshot` ;
  sous-libellé : `POST /api/events/<id>/sub_label`.
- Dossiers d'exports : `/api/cases` (GET, POST), `/api/cases/<id>` (PATCH, DELETE `?delete_exports=`), `POST /api/exports/reassign`.
- Groupes de caméras : `PUT /api/config/set` avec `config_data.camera_groups` (valeur nulle = suppression).
- Configuration : `GET /api/config/raw`, `POST /api/config/save?save_option=saveonly|restart` (texte brut).
- Chat : `POST /api/chat/completion` sans flux ; la conversation renvoyée par Frigate est rejouée telle quelle,
  les actions d'écriture attendent `tool_decisions` (approve / reject).
- Un refus 400 de Frigate affiche son message (ligne fautive de la config, IA non configurée…).
- Assistant de classification (comme `ClassificationModelWizardDialog` de Frigate) : `generate_examples/state|object`,
  `PUT /api/config/set` (`classification.custom.<modèle>`), `dataset/<classe>/create`, `train` ;
  abandon : `DELETE /api/classification/<modèle>`.
- Tous les noms (visage, modèle, catégorie, fichier) sont encodés segment par segment ; `/`, `..` refusés.
- nginx de Frigate garde les GET de l'API 5 s en cache : l'app envoie `X-Cache-Bypass: 1`, comme l'interface de Frigate.
- Frigate 0.18 : l'état « vu » est propre à chaque compte ; `/api/review/<id>` ne le renvoie pas, la liste si.
- Frigate 0.18 : un compte viewer peut lancer un export (202) ; configuration et groupes restent réservés à l'admin.

## Validé sur un vrai serveur (déc. 2026, Pixel 9)

- Connexion locale `https://<ip>:8971`, login Frigate, certificat auto-signé épinglé.
  Le port 5000 (HTTP, sans authentification) est refusé, avec un message dédié.
- Live en WebRTC, en local (VPN) et en 4G via Pangolin.
- Miniatures de l'onglet Review.
- Accès distant Pangolin par lien partageable : en-têtes `P-Access-Token-Id` et `P-Access-Token`,
  « Persister la session » décoché (le jeton part à chaque requête).

## Validé sur le Frigate de démo (0.18.4, déc. 2026)

Tests `real_server_test`, `real_app_test` et `real_frigate_*` :

- Connexion par compte Frigate, mot de passe faux refusé, empreinte TLS fausse refusée.
- Caméras, zones, groupes, santé, courbes, stockage, objets en mouvement.
- Reviews, objets suivis, parcours, enregistrements par jour, activité de mouvement, recherche de mouvement.
- Médias par le proxy : images, miniatures, vue debug, image d'un enregistrement, playlist HLS, direct MP4 (pont MSE).
- WebRTC : réponse de go2rtc à l'offre d'un vrai client ; caméra en AAC : pas d'audio en WebRTC, comme prévu.
- Écritures admin : vu / non vu, bascule (WebSocket), événement manuel, export, renommage, dossier, groupe,
  sous-libellé, description.
- Compte viewer : lectures permises, configuration et groupes refusés avec « réservée aux administrateurs ».
- Configuration YAML, journaux Frigate, go2rtc et nginx, visages, classification, chat (IA absente : message).
- Notification d'une vraie alerte par le WebSocket, image comprise ; alerte « caméra hors ligne ».
- Tous les écrans de l'app, téléphone et tablette, police ×1,3, sans erreur d'affichage.
- Android TV (1920×1080) : navigation à la télécommande jusqu'au direct, cadre de focus visible, pas de micro.
- Widget « Alertes récentes » : trois vraies alertes et leurs miniatures (côté cœur).

## À vérifier sur un vrai serveur

- Sur une vraie TV : installation, télécommande, fenêtre d'alerte, scan du QR code depuis le téléphone (testés hors appareil).
- Widgets, raccourci épinglé, tuile, image dans l'image, raccourcis du lanceur, actions « Marquer vue » et « Silence 1 h » : non testés sur un téléphone (pas d'émulateur ici).
- Exclusion de l'optimisation de batterie : fenêtre système selon le constructeur.
- Stockage par caméra (`/api/recordings/storage`) et badge des alertes non vues (`/api/review/summary`) : formats lus dans le code de Frigate.
- Les écrans principaux sont couverts par des tests de fumée contre un faux Frigate (police ×1,3, téléphone et tablette), lecteur en repli MP4 compris ; WebRTC ne l'est pas.
- Tuile : Android peut refuser de lancer la surveillance depuis le volet ; l'app s'ouvre alors et la relance.
- Groupes : renommage.
- Chat IA : réponses longues (délai de 3 min), demandes d'accord.
- Jeton Pangolin faux ou révoqué : « Connexion SSO requise », aucune donnée (302 attendu).
- Réception d'une notification d'alerte sur le téléphone (service Android, bouton « Ouvrir le clip ») ; la chaîne côté cœur est validée sur la démo.
- Relance du service après redémarrage du téléphone.
- Lecture d'un clip Review (HLS) en entier.
- Connexion SSO Pangolin dans la WebView (capture de la session, puis surveillance en distant).
- Certificat client (mTLS) derrière un proxy qui l'exige.
- Écran Santé sur Frigate 0.19 (0.18 validé sur la démo).
- Recherche sémantique : exige `semantic_search` activé ; message affiché sinon.
- Lecture d'une heure d'enregistrement complète, et d'un export MP4.
- PTZ et redémarrage (pas de caméra PTZ sur la démo, redémarrage non lancé).
- Vue Mouvement sur une journée chargée (fluidité des images à ×16).
- Assistant de classification : non testé sur un vrai serveur (droits admin requis, génération longue).
- Lecteur : heure réelle affichée (début du clip ±1 s selon le découpage des segments).
- Visages : ajout d'une photo (multipart `file`), tri des récents ; classification : entraînement.
- Ordre des images récentes de classification (tri par nom de fichier).
- Interphone : dépend du retour audio (backchannel) de la caméra dans go2rtc ; permission micro demandée à l'usage.

- Comportement de Pangolin sur une requête non authentifiée (302 attendu).
- Lecture du MP4 fragmenté continu par ExoPlayer, et latence réelle.
- Support H.265 (`hvc1`) selon le décodeur du téléphone.
