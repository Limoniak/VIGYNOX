# Développer

[← Retour au README](../README.md)

## Contenu du dépôt

| Dossier | Rôle |
|---|---|
| `crates/frigate-core` | Cœur Rust : réseau local et distant, Pangolin, mTLS, notifications, proxy média, installation sur la télé |
| `app/` | Application Flutter (Material You), code Android en Kotlin et pont Rust `app/rust` |
| `branding/` | Logo, symbole et icône vectorisés depuis la charte (SVG couleur, clair et monochrome) |
| `docs/` | Page du projet (GitHub Pages) et cette documentation |
| `tools/` | Frigate de démo et création de la clé de signature |

Palette : Deep Navy `#101827`, Electric Blue `#3185F5`, Soft White `#F4F6FA`.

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

Clé de signature, une seule fois, sur votre ordinateur (Java 17+, `openssl`, `gh auth login` fait) :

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
gh repo clone Limoniak/VIGYNOX && cd VIGYNOX && tools/signing/creer-cle.sh
```

Le script crée la clé avec un mot de passe aléatoire, remplit les quatre secrets `ANDROID_*` du dépôt
et garde une copie dans `~/vigynox-signature` (`vigynox.jks`, `mot-de-passe.txt`).

> [!WARNING]
> Rangez ce dossier dans votre gestionnaire de mots de passe, puis effacez-le du disque. Clé perdue : plus aucune mise à jour
> possible, il faudrait désinstaller l'app partout. Le script refuse d'écraser une clé existante.

L'app se met à jour toute seule depuis ces releases, sur le téléphone et la TV (`Updater.kt`) :

- Recherche deux fois par jour, hors données mobiles ; installation quand l'app n'est pas à l'écran.
  Réglages › « Mises à jour automatiques » vérifie tout de suite.
- À faire une fois par appareil : Réglages › « Activer les mises à jour automatiques », puis autoriser VIGYNOX à
  installer des applis. TV sans cet écran : `adb shell appops set io.github.limoniak.vigynox REQUEST_INSTALL_PACKAGES allow`.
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
(`specialUse`) qui garde le WebSocket de Frigate ouvert et affiche les alertes. Au choix, `PushReceiver.kt` et `push.rs` : réveil par Google.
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
- Accès distant Pangolin par connexion SSO dans l'app (Frigate 0.18.4, v0.1.11).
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
- Surveillance des alertes à distance après une connexion SSO Pangolin.
- Certificat client (mTLS) derrière un proxy qui l'exige.
- Réveil par Google avec de vrais services Google Play : inscription (liaison `c2dm.intent.REGISTER`, comme Firebase et UnifiedPush 3.1), refus et réception simulés sur émulateur, envoi vérifié côté Frigate 0.18.4. La diffusion `com.google.iid.TOKEN_REQUEST`, employée en v0.1.27, est restée sans réponse sur un vrai téléphone.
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
