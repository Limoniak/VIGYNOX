# frigate-mobile

Client mobile **en lecture seule** pour Frigate NVR (0.18 / 0.19) : live, review, notifications locales, santé.
Le téléphone n'envoie aucune commande à Frigate.

## Contenu

| Dossier | Rôle |
|---|---|
| `crates/frigate-core` | Cœur Rust : réseau local/distant, Pangolin, mTLS, notifications, proxy média |
| `app/` | Application Flutter (Material You) et pont Rust `app/rust` |

## Écrans

| Onglet | Contenu |
|---|---|
| Live | Dernière image de chaque caméra ; direct en WebRTC, repli MP4 |
| Review | Alertes et détections par jour, filtres, clip HLS |
| Santé | Version, caméras hors ligne, détecteurs, stockage, mise à jour disponible |
| Serveurs | Serveurs, état de la surveillance, notifications et leurs règles |

Accès distant : jeton Pangolin en en-têtes, ou connexion SSO dans une WebView (bouton
« Connexion SSO Pangolin » du serveur, ou notification « Reconnexion requise »).
Certificat client (mTLS) en PEM, si le proxy l'exige.

## Tester

```bash
cargo test
cargo clippy --all-targets
cargo build -p rust_lib_frigate_mobile && (cd app && flutter test)   # dont le pont Dart ↔ Rust
```

APK (Flutter, SDK et NDK Android installés) :

```bash
cd app && flutter build apk --release   # toutes les architectures, core Rust compris
```

## Secrets

Mots de passe, en-têtes Pangolin et cookies SSO sont chiffrés (AES-256-GCM) dans la base SQLite par le core.
La clé de chiffrement est elle-même chiffrée par une clé du Keystore Android, non exportable.
La base et la clé sont exclues des sauvegardes : après une restauration, les serveurs sont à ressaisir.

## Notifications

Diagnostic : l'onglet Serveurs affiche l'état de la connexion en direct de chaque serveur, et les
journaux du core vont dans logcat (`adb logcat -s frigate`).

Interrupteur « Notifications » dans l'onglet Serveurs. Il démarre un service Android au premier plan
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

## Validé sur un vrai serveur (déc. 2026, Pixel 9)

- Connexion locale `https://<ip>:8971`, login Frigate, certificat auto-signé épinglé.
  Le port 5000 (HTTP, sans authentification) est refusé, avec un message dédié.
- Live en WebRTC, en local (VPN) et en 4G via Pangolin.
- Miniatures de l'onglet Review.
- Accès distant Pangolin par lien partageable : en-têtes `P-Access-Token-Id` et `P-Access-Token`,
  « Persister la session » décoché (le jeton part à chaque requête).

## À vérifier sur un vrai serveur

- Jeton Pangolin faux ou révoqué : « Connexion SSO requise », aucune donnée (302 attendu).
- Réception d'une notification d'alerte (service, image, bouton « Ouvrir le clip »).
- Relance du service après redémarrage du téléphone.
- Lecture d'un clip Review (HLS) en entier.
- Connexion SSO Pangolin dans la WebView (capture de la session, puis surveillance en distant).
- Certificat client (mTLS) derrière un proxy qui l'exige.
- Écran Santé sur Frigate 0.18 et 0.19 (champs de `/api/stats`).

- Comportement de Pangolin sur une requête non authentifiée (302 attendu).
- Lecture du MP4 fragmenté continu par ExoPlayer, et latence réelle.
- Support H.265 (`hvc1`) selon le décodeur du téléphone.
