<div align="center">

<img src="docs/images/logo.svg" width="96" alt="Logo de Camera Surveillance">

# Camera Surveillance

### Tes caméras, enregistrées sur ton propre PC.

Enregistrement en boucle pour les caméras RTSP/ONVIF, USB et « appli seulement », et un tableau de bord sur cet ordinateur seulement :
direct, retour sur une ligne du temps, repères de mouvement, zoom et export de clips.

[![Site web](https://img.shields.io/badge/Site_web-videos_%26_guides-ef4444?style=for-the-badge&logo=googlechrome&logoColor=white)](https://sd-tech-sol.github.io/camera-surveillance-app/)
[![Bande-annonce](https://img.shields.io/badge/Bande--annonce-1:24-fbbf24?style=for-the-badge&logo=youtube&logoColor=black)](https://sd-tech-sol.github.io/camera-surveillance-app/#videos)

![Windows 10 · 11](https://img.shields.io/badge/Windows-10_·_11-0078d4)
![Python · FFmpeg · MediaMTX](https://img.shields.io/badge/Python_·_FFmpeg_·_MediaMTX-555)
[![License: MIT](https://img.shields.io/badge/license-MIT-ef4444.svg)](LICENSE)

<img src="docs/images/rewind-preview.webp" alt="Le vrai tableau de bord avec des caméras inventées : retour sur la ligne du temps jusqu'à un repère de mouvement, où un chat inventé traverse une cour dessinée" width="100%">

[Site web](https://sd-tech-sol.github.io/camera-surveillance-app/) ·
[Vidéos](https://sd-tech-sol.github.io/camera-surveillance-app/#videos) ·
[Installation](#installation) ·
[Sous le capot](#sous-le-capot) ·
[English](README.md) · **Français**

</div>

<table>
<tr>
<td width="33%" valign="top"><b>🔁 Enregistrement en boucle</b><br>Conservation par caméra; les plus vieux fichiers partent en premier et une réserve d'espace disque est gardée.</td>
<td width="33%" valign="top"><b>🎥 Plusieurs types de caméras</b><br>RTSP copié sans réencodage, USB avec encodage NVIDIA quand il est là, caméras « appli seulement » par l'émulateur Android officiel de Google.</td>
<td width="33%" valign="top"><b>⏪ Retour et mouvement</b><br>Une ligne du temps de 1 à 48 heures avec repères de mouvement et sensibilité réglable.</td>
</tr>
<tr>
<td valign="top"><b>✂️ Clips et captures</b><br>Marque un début et une fin pour garder un clip, ou garde l'image affichée.</td>
<td valign="top"><b>🔐 Mots de passe protégés</b><br>Chiffrés avec DPAPI de Windows; les URL des flux n'en contiennent jamais.</td>
<td valign="top"><b>🏠 Cet ordinateur seulement</b><br>Tableau de bord et serveur vidéo sur 127.0.0.1. Pas de télémétrie, pas de service externe.</td>
</tr>
</table>

**Nouveau ici?** Regarde la [bande-annonce et trois courts guides](https://sd-tech-sol.github.io/camera-surveillance-app/#videos) (voix anglaise, sous-titres français et anglais),
filmés dans le vrai tableau de bord avec des caméras inventées et des scènes dessinées.

---

Enregistrement en boucle et tableau de bord pour **vos propres** caméras, sous Windows 10/11, avec des outils libres et officiels.

## Ce que ça fait
- **Enregistrement en boucle** par caméra, fichiers de 10 minutes, durée de conservation réglable (les plus vieux sont supprimés, réserve de disque respectée).
- **Tableau de bord local** (`http://127.0.0.1:8765`, uniquement cet ordinateur) : direct, retour en arrière sur la ligne de temps, repères de mouvement, zoom, extraction de clips, mosaïque, espace disque détaillé par caméra.
- **Types de caméras** :
  - **RTSP / ONVIF** (Hikvision, Dahua, Reolink, Tapo, Axis, Foscam…) : FFmpeg copie le flux sans le réencoder (très léger).
  - **USB** (de cet ordinateur, ou d'un autre PC du réseau via le kit `kit-autre-pc`) : encodage matériel NVIDIA si disponible.
  - **Caméras « application seulement »** (qui n'ont pas de flux RTSP, p. ex. certaines caméras Wi-Fi avec l'application OSAIO) : l'application tourne dans l'émulateur Android officiel de Google, sans fenêtre, et son écran est enregistré.
  - Flux HTTP/MJPEG (téléphone, Raspberry Pi…).
- **Recherche automatique** (`scripts\Chercher-Cameras.cmd`, ou ➕ Caméra dans le tableau de bord) : trouve les caméras RTSP/ONVIF de vos réseaux privés ; **vous choisissez** celles à ajouter.
- **Arrière-plan** : tout démarre sans fenêtre ; démarrage automatique à l'ouverture de session (facultatif).

## Installation
Prérequis : Windows 10/11 64 bits, PowerShell 5.1 (inclus dans Windows), Python 3.9+, FFmpeg. Pour les caméras « application » : virtualisation activée (BIOS + fonctionnalité Windows *Plateforme de l'hyperviseur Windows*), ~12 Go libres pendant l'installation, ~7 Go ensuite.

```powershell
git clone <adresse du dépôt> CameraSurveillance
cd CameraSurveillance
.\Installer.ps1 -Verifier                  # ne télécharge rien : vérifie les prérequis et les adresses
.\Installer.ps1 -InstallerDependances      # installe Python et FFmpeg avec winget s'ils manquent (puis rouvrir PowerShell)
.\Installer.ps1                            # installation complète
.\Installer.ps1 -SansAndroid               # caméras RTSP / USB seulement (~110 Mo, aucun émulateur)
```
Options : `-Dossier D:\Cameras` (où ranger enregistrements et exports), `-DemarrageAuto` (tâche planifiée : démarrage à l'ouverture de session, puis vérification toutes les 5 minutes qui relance seulement ce qui est tombé ; votre compte, sans droits élevés). Pour arrêter la surveillance pour de bon, désactivez d'abord la tâche `Camera-Surveillance-Demarrage`.

L'installeur ne télécharge que depuis les sources officielles et **vérifie les sommes de contrôle** : Android Emulator, platform-tools et image Android 14 Google Play depuis `dl.google.com` (SHA-1 du catalogue de Google) ; MediaMTX depuis les versions officielles du projet (version et SHA-256 épinglés dans `Installer.ps1`). Il ne touche ni au pare-feu, ni à Windows Defender, ni au routeur, et ne crée aucun compte.

### Première utilisation avec une caméra « application »
1. `.\scripts\Fenetre-Android.ps1` : ouvre l'émulateur avec fenêtre (premier démarrage : 1 à 3 minutes).
2. Dans l'émulateur : Play Store → installez l'application de votre caméra, **connectez-vous avec votre propre compte**, affichez la caméra en plein écran.
3. Fermez la fenêtre. Double-clic sur le raccourci **Camera Surveillance** du Bureau : l'enregistrement et le tableau de bord démarrent en arrière-plan.

> L'ouverture automatique de la caméra dans l'application est réglée pour OSAIO (`com.afar.osaio`). Une autre application sera lancée, mais il faudra adapter `Lancer-Camera.ps1` pour qu'elle ouvre la caméra seule.

### Caméras RTSP, USB, réseau
Tableau de bord → **➕ Caméra** : un aide-mémoire par type, des commandes à copier, la recherche des caméras USB et du réseau. En ligne de commande : `scripts\Ajouter-Camera.ps1` (voir l'en-tête du script). Un exemple de configuration est dans `cameras.exemple.json`.

## Sous le capot

```mermaid
flowchart LR
    A["Caméras RTSP / ONVIF"] --> F["FFmpeg<br/>fichiers MKV de 10 minutes"]
    U["Caméras USB"] --> F
    O["Caméras appli seulement<br/>émulateur Android, sans fenêtre"] --> F
    A --> X["MediaMTX<br/>direct HLS sur 127.0.0.1"]
    F --> S["Serveur Python du tableau de bord<br/>127.0.0.1 seulement"]
    X --> B["Tableau de bord dans ton navigateur<br/>direct · ligne du temps · mouvement · clips"]
    S --> B
```

| Partie | Ce qu'elle fait | Technologies |
|---|---|---|
| Enregistrement | Un processus FFmpeg par caméra; RTSP copié tel quel, USB encodé sur la carte graphique quand c'est possible | FFmpeg, PowerShell |
| Direct | HLS à faible latence servi sur 127.0.0.1 | MediaMTX, hls.js |
| Tableau de bord | Segments, analyse du mouvement, export de clips, stockage, ajout de caméras | Bibliothèque standard Python |
| Caméras appli seulement | L'appli de la caméra dans l'émulateur officiel de Google, son écran enregistré | Android Emulator |
| Secrets | Mots de passe des caméras chiffrés pour ton compte Windows | DPAPI |
| Démarrage auto | Tâche planifiée à l'ouverture de session, qui ne relance que ce qui s'est arrêté, toutes les 5 minutes | Planificateur de tâches |

## Sécurité et vie privée
- Tout reste **sur votre ordinateur** : le tableau de bord n'écoute que `127.0.0.1` ; le serveur vidéo (MediaMTX) aussi. Aucune télémétrie ajoutée, aucun service externe.
- **Aucun mot de passe en clair** : ceux des caméras sont chiffrés avec Windows (DPAPI, liés à votre compte Windows) dans `secrets\`. Les adresses de flux ne contiennent jamais de mot de passe. `secrets\`, `cameras.json` et `avd\` (qui contient vos sessions d'applications) sont exclus de git.
- **Recherche réseau** : n'analyse que des adresses privées (192.168.x.x, 10.x.x.x, 172.16–31.x.x), jamais Internet ; ne devine jamais un mot de passe ; une seule tentative par caméra (pour ne pas la verrouiller) ; vous cochez ce qui est ajouté.
- Le kit « autre PC » diffuse en RTSP **non chiffré** sur le réseau local, protégé par mot de passe : ne jamais rediriger ce port vers Internet.
- Le script ne désactive pas le pare-feu ni l'antivirus et ne modifie pas le routeur ni les caméras.

## Avertissement d'usage
Utilisez cet outil **uniquement sur des caméras qui vous appartiennent ou dont le propriétaire a donné son accord**, et sur des réseaux que vous avez le droit d'analyser. Filmer ou enregistrer des personnes (voisins, locataires, employés, visiteurs, son) est encadré par la loi (vie privée, consentement, affichage) : renseignez-vous sur les règles de votre pays ou région. L'outil est fourni tel quel, sans garantie (licence MIT).

## État des tests
Testé sur un PC Windows 11 : caméra « application » dans l'émulateur (enregistrement 24 h/24, tableau de bord, extraction de clips), USB locale (webcam, avec son), flux RTSP et MJPEG avec **sources de test locales**, recherche réseau avec de fausses caméras (ouverte, protégée, mauvais mot de passe), installation complète dans un dossier neuf. **Non testé** : de vraies caméras IP de marques variées, le partage depuis un second PC réel, d'autres versions de Windows, les cartes graphiques non NVIDIA (repli sur le processeur). Les adresses de flux par marque sont des exemples à vérifier dans la notice de votre caméra. Les retours sont bienvenus.

## Limites
- Seules les caméras exposant RTSP/ONVIF sont détectées automatiquement ; les autres s'ajoutent à la main.
- Le PC ne doit pas se mettre en veille pour enregistrer 24 h/24.
- Chaque émulateur Android supplémentaire consomme environ 3,7 Go de mémoire et 6 % du processeur.

## Désinstallation
Fermez le tableau de bord, supprimez la tâche planifiée `Camera-Surveillance-Demarrage` si créée (`Unregister-ScheduledTask`), le raccourci du Bureau et le dossier. Les enregistrements sont dans le dossier indiqué à l'installation (`-Dossier`), à supprimer à la main si vous le souhaitez.

## Licences
MIT (voir `LICENSE`). Utilise MediaMTX (MIT), hls.js (Apache-2.0, dossier `dashboard\vendor`), FFmpeg, et l'émulateur et les outils Android de Google, téléchargés depuis leurs sources officielles et soumis à leurs propres licences.
