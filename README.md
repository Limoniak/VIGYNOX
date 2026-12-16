# frigate-mobile

Client mobile **en lecture seule** pour Frigate NVR (0.18 / 0.19) : live, review, notifications locales, santé.
Le téléphone n'envoie aucune commande à Frigate.

## Contenu

| Dossier | Rôle |
|---|---|
| `crates/frigate-core` | Cœur Rust : réseau local/distant, Pangolin, mTLS, notifications, proxy média |
| `app/` | Application Flutter (étape 4, à venir) |

## Tester

```bash
cargo test
cargo clippy --all-targets
```

## Points vérifiés dans le code source de Frigate (branche dev, déc. 2026)

- WebSocket `/ws` : `{"topic": "reviews", "payload": "<JSON encodé>"}`, types `new` / `update` / `end` / `genai`.
- Résumé GenAI : `after.data.metadata.title` et `shortSummary`.
- Les URL locale et distante sont en HTTPS ; seule la locale peut être épinglée (certificat auto-signé de Frigate).
- Login : `POST /api/login {"user","password"}` → cookie JWT ; Frigate rafraîchit ce cookie seul.
- Un client sans en-tête `Origin` est traité comme client natif (pas de contrôle cross-origin).
- WebRTC : `POST /api/go2rtc/webrtc?src=<flux>` ; MSE : `/live/mse/api/ws?src=<flux>`.
- VOD : `/vod/event/<id>/master.m3u8`, `/vod/<cam>/start/<t>/end/<t>/master.m3u8`.
- Pas de route `stream.mp4` : le repli live est un pont MSE → MP4 fragmenté dans le proxy local.

## À vérifier sur un vrai serveur

- Comportement de Pangolin sur une requête non authentifiée (302 attendu).
- Lecture du MP4 fragmenté continu par ExoPlayer, et latence réelle.
- Support H.265 (`hvc1`) selon le décodeur du téléphone.
