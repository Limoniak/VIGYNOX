<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="branding/logo-clair.svg">
  <img src="branding/logo.svg" alt="VIGYNOX" width="380">
</picture>

### Votre Frigate, sur le téléphone et sur la télé

Le direct, les alertes et la recherche de [Frigate NVR](https://frigate.video), dans une application Android<br>
reliée directement à votre serveur. Aucun compte à créer, aucun service tiers pour les alertes.

[![Dernière version](https://img.shields.io/github/v/release/Limoniak/VIGYNOX?label=version&color=3185F5)](https://github.com/Limoniak/VIGYNOX/releases/latest)
[![Tests](https://img.shields.io/github/actions/workflow/status/Limoniak/VIGYNOX/core.yml?branch=main&label=tests)](https://github.com/Limoniak/VIGYNOX/actions/workflows/core.yml)
![Android 8 ou plus récent](https://img.shields.io/badge/Android-8%2B-101827)
![Frigate 0.18 et 0.19](https://img.shields.io/badge/Frigate-0.18%20%7C%200.19-101827)

**[⬇️ Télécharger](https://github.com/Limoniak/VIGYNOX/releases/latest)** ·
**[🌐 Page du projet](https://limoniak.github.io/VIGYNOX/)** ·
**[📖 Toutes les fonctions](docs/FONCTIONS.md)** ·
**[🛠️ Développer](docs/DEVELOPPEMENT.md)**

<br>

<img src="docs/img/phone-live.webp" alt="Grille des caméras en direct" width="23%">
<img src="docs/img/phone-explore.webp" alt="Recherche parmi les objets suivis" width="23%">
<img src="docs/img/phone-stats.webp" alt="Statistiques des alertes sur 7 jours" width="23%">
<img src="docs/img/phone-regle.webp" alt="Réglage d'une règle de notification" width="23%">

</div>

## ✨ L'essentiel

| Fonction | Ce qu'elle fait |
|---|---|
| 🎥 **Direct** | Toutes les caméras en vidéo dans la grille. Zoom, son, interphone et PTZ en plein écran. |
| ⏪ **Chronologie** | Faites défiler les dernières heures sous le direct pour revoir l'instant. |
| 🔔 **Alertes** | Avec image, sans service de notification tiers. Règles par caméra, objet, zone, horaire et mode. |
| 🎯 **Moins de fausses alertes** | Signalez-les : l'app propose le bon réglage et l'écrit dans Frigate, avec votre accord. |
| 🔎 **Recherche** | Objets suivis, visages, parcours, exports, statistiques. |
| 📺 **Android TV** | L'alerte s'affiche en vidéo par-dessus ce que vous regardez. |
| 🏠 **Écran d'accueil** | Widgets, tuile des réglages rapides, raccourci vers une caméra. |
| 🔄 **Mises à jour** | L'app installe seule ses nouvelles versions. |

## 🚀 Installer

Il faut un serveur Frigate 0.18 ou 0.19, et un appareil sous Android 8 ou plus récent.

1. Téléchargez le fichier de votre appareil depuis la [dernière version](https://github.com/Limoniak/VIGYNOX/releases/latest), puis ouvrez-le.

   | Appareil | Fichier |
   |---|---|
   | Téléphone ou tablette | `arm64-v8a.apk` |
   | Android TV ou Google TV | [depuis le téléphone](#-sur-la-télé), ou `armeabi-v7a.apk` |

2. Ajoutez votre serveur :
   - **à la maison**, l'adresse `https://<ip-de-frigate>:8971` ; l'app vous fait accepter le certificat de Frigate ;
   - **à distance**, votre adresse [Pangolin](https://github.com/fosrl/pangolin) ; sa page de connexion s'ouvre si besoin.
3. Dans **Réglages**, activez les **notifications** et les **mises à jour automatiques**.

> [!NOTE]
> Le port 5000 de Frigate est refusé : il est en clair et sans mot de passe. Utilisez le 8971.

## 📺 Sur la télé

<div align="center">
<img src="docs/img/tv-alerte.webp" alt="Alerte en vidéo par-dessus les réglages de la télé" width="48%">
<img src="docs/img/tv-live.webp" alt="Grille des caméras sur la télé" width="48%">
</div>

Rien à taper à la télécommande :

1. **Installer** : sur le téléphone, Réglages › « Installer sur une télé ». Le débogage doit être activé sur la télé ; l'app explique comment.
2. **Connecter** : sur la télé, « Configurer depuis mon téléphone » affiche un QR code. Sur le téléphone, menu ⋮ du serveur › « Envoyer vers une télé », puis scannez.
3. **Régler** : Réglages › « Fenêtres d'alerte » pour choisir caméras, taille, position et durée, avec un bouton d'essai.

## 🎯 Trop d'alertes ?

| Problème | Solution |
|---|---|
| Une branche ou une statue, toujours au même endroit | « Ce n'était rien » sur deux ou trois alertes, puis Réglages › « Réduire les fausses alertes » |
| Les passants et les voitures de la rue | Dessinez une zone chez vous dans Frigate et exigez-la pour les alertes |
| Des objets qui ne font que passer | « Présence minimale » dans la règle |
| Des alertes quand vous êtes chez vous | Réservez la règle aux modes Absent et Nuit |
| Vous-même | Reconnaissance faciale de Frigate, puis « Ignorer les personnes reconnues » |

« Simuler une alerte » vous dit quelle règle s'applique, ou pourquoi rien ne sonnerait.

## 🔒 Sécurité

- **Identifiants chiffrés** sur l'appareil (AES-256-GCM), avec une clé protégée par le Keystore Android.
- **HTTPS obligatoire** : le certificat local de Frigate est vérifié par son empreinte.
- **Accès distant** : connexion SSO ou jeton Pangolin, certificat client (mTLS) en option.
- **Envoi vers la télé chiffré de bout en bout** : la clé n'existe que dans le QR code, valable une fois, 5 minutes.
- **Droits de Frigate respectés** : l'app ne peut rien faire de plus que votre compte.
- **Verrou** de l'app par empreinte, visage ou code.

## 🧩 Sous le capot

Interface en **Flutter**, cœur en **Rust** (réseau, chiffrement, notifications), intégration Android en **Kotlin**.
Tests, compilation et publication des APK signés passent par GitHub Actions. Les détails sont dans
[Développer](docs/DEVELOPPEMENT.md), avec la liste de ce qui est validé et de ce qui reste à vérifier sur de vrais appareils.

---

<div align="center">

VIGYNOX est un client indépendant, sans lien avec l'équipe de Frigate.<br>
Captures faites avec un Frigate de démonstration. Vidéos : [Intel sample-videos](https://github.com/intel-iot-devkit/sample-videos), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

</div>
