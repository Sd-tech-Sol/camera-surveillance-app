# Camera Surveillance

Enregistrement en boucle et tableau de bord pour **vos propres** caméras, sous Windows 10/11, avec des outils libres et officiels.

*English summary: a Windows tool that records your own cameras in a loop (RTSP/ONVIF, USB, or cameras that only work through their Android app, run in Google's official Android Emulator), with a local web dashboard (live view, rewind, motion markers, clip export, storage per camera) and a network scanner that finds RTSP/ONVIF cameras on your private network. Everything runs locally; passwords are never stored in clear text. The documentation below is in French.*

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
Options : `-Dossier D:\Cameras` (où ranger enregistrements et exports), `-DemarrageAuto` (tâche planifiée à l'ouverture de session, votre compte, sans droits élevés).

L'installeur ne télécharge que depuis les sources officielles et **vérifie les sommes de contrôle** : Android Emulator, platform-tools et image Android 14 Google Play depuis `dl.google.com` (SHA-1 du catalogue de Google) ; MediaMTX depuis les versions officielles du projet (version et SHA-256 épinglés dans `Installer.ps1`). Il ne touche ni au pare-feu, ni à Windows Defender, ni au routeur, et ne crée aucun compte.

### Première utilisation avec une caméra « application »
1. `.\scripts\Fenetre-Android.ps1` : ouvre l'émulateur avec fenêtre (premier démarrage : 1 à 3 minutes).
2. Dans l'émulateur : Play Store → installez l'application de votre caméra, **connectez-vous avec votre propre compte**, affichez la caméra en plein écran.
3. Fermez la fenêtre. Double-clic sur le raccourci **Camera Surveillance** du Bureau : l'enregistrement et le tableau de bord démarrent en arrière-plan.

> L'ouverture automatique de la caméra dans l'application est réglée pour OSAIO (`com.afar.osaio`). Une autre application sera lancée, mais il faudra adapter `Lancer-Camera.ps1` pour qu'elle ouvre la caméra seule.

### Caméras RTSP, USB, réseau
Tableau de bord → **➕ Caméra** : un aide-mémoire par type, des commandes à copier, la recherche des caméras USB et du réseau. En ligne de commande : `scripts\Ajouter-Camera.ps1` (voir l'en-tête du script). Un exemple de configuration est dans `cameras.exemple.json`.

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
