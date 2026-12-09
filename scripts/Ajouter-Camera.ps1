# Ajoute une camera au systeme (enregistrement en boucle + direct + historique dans le tableau de bord).
#
# Camera RTSP / ONVIF (autre marque, sans emulateur - la plus legere) :
#   .\Ajouter-Camera.ps1 -Type rtsp -Nom "Garage" -Url rtsp://192.168.1.50:554/stream1 -Utilisateur admin
#   (le mot de passe est demande de facon masquee ; il est chiffre avec DPAPI dans secrets\<id>.dpapi, jamais ecrit en clair)
# Camera USB / carte de capture branchee sur CE PC (voir Detecter-Cameras.ps1) :
#   .\Ajouter-Camera.ps1 -Type usb -Nom "Salon" -Device "Brio 100" -Audio "Microphone (Brio 100)"
# Camera USB sur un AUTRE PC : y lancer kit-autre-pc\Partager-Camera.ps1, puis ici -Type rtsp avec l adresse qu il affiche.
# Flux http(s):// MJPEG (telephone, Raspberry Pi...) : -Type rtsp -Url http://adresse:port/chemin
# Camera OSAIO dans un NOUVEL emulateur (a connecter ensuite a OSAIO : Fenetre-Android.ps1 -Avd <id>) :
#   .\Ajouter-Camera.ps1 -Type android -Nom "Cour" -NouvelEmulateur
# Camera OSAIO dans l'emulateur existant (mosaique OSAIO a l'ecran ; zone de l'ecran 1280x720 = "x,y,largeur,hauteur") :
#   .\Ajouter-Camera.ps1 -Type android -Nom "Cour" -Crop "640,0,640,360"
param(
  [Parameter(Mandatory)][ValidateSet('rtsp', 'android', 'usb')][string]$Type,
  [Parameter(Mandatory)][string]$Nom,
  [string]$Id,
  [string]$Url,
  [string]$Mac,                  # adresse MAC de la camera (permet de la retrouver si son IP change)
  [string]$Utilisateur,
  [int]$Retention = 48,
  [int]$DebitKbps = 1500,
  [string]$Avd,
  [string]$Crop,
  [string]$Device,                 # usb : nom de la camera (voir Detecter-Cameras.ps1)
  [string]$Audio,                  # usb : nom du micro (facultatif)
  [string]$Taille,                 # usb : ex. 1280x720 (sinon essais automatiques)
  [int]$Fps,
  [switch]$NouvelEmulateur,
  [switch]$SansTest,
  [securestring]$MotDePasse,     # facultatif (automatisation) ; sinon demande masquee
  [switch]$MotDePasseStdin       # lit le mot de passe sur l entree standard (utilise par chercher_cameras.py ; jamais sur la ligne de commande)
)
$ErrorActionPreference = 'Stop'
trap { Write-Host "ERREUR: $($_.Exception.Message)"; exit 1 }
. "$PSScriptRoot\Commun.ps1"
$root = $script:Racine
$cfg = Lire-Cameras

# Identifiant : minuscules, chiffres, tirets (derive du nom)
if (-not $Id) {
  $n = $Nom.Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', ''
  $Id = ($n.ToLower() -replace '[^a-z0-9]+', '-').Trim('-'); if (-not $Id) { $Id = 'camera' }
  if ($Id.Length -gt 32) { $Id = $Id.Substring(0, 32).Trim('-') }
}
if ($Id -notmatch '^[a-z0-9_-]{1,32}$') { throw "Identifiant invalide : $Id (a-z, 0-9, - et _, 32 caracteres max)" }
if ($cfg.cameras | Where-Object { $_.id -eq $Id }) { throw "Une camera '$Id' existe deja (choisir un autre -Id)." }
if ($Retention -lt 1 -or $Retention -gt 720) { throw 'Retention : 1 a 720 heures.' }

$cam = [ordered]@{ id = $Id; nom = $Nom; type = $Type; actif = $true; retention_hours = $Retention; debit_kbps = $DebitKbps }

if ($Type -eq 'rtsp') {
  if (-not $Url -or $Url -notmatch '^(rtsps?|https?)://') { throw 'Il faut -Url rtsp://adresse:port/chemin (ou http://... pour un flux MJPEG)' }
  if ($Url -match '^[a-z]+://[^/]*@') { throw "N'ecrivez pas le mot de passe dans l'adresse : utilisez -Utilisateur (le mot de passe sera demande de facon masquee)." }
  $cam.url = $Url
  if ($Mac -match '^[0-9a-fA-F]{2}(-[0-9a-fA-F]{2}){5}$') { $cam.mac = $Mac.ToLower() }
  if ($Utilisateur) {
    $cam.utilisateur = $Utilisateur
    $mdp = if ($MotDePasse) { $MotDePasse } elseif ($MotDePasseStdin) { [Console]::InputEncoding = New-Object Text.UTF8Encoding $false; ConvertTo-SecureString ([Console]::In.ReadLine()) -AsPlainText -Force } else { Read-Host "Mot de passe de la camera '$Nom'" -AsSecureString }
    New-Item -ItemType Directory "$root\secrets" -Force | Out-Null
    $mdp | ConvertFrom-SecureString | Set-Content "$root\secrets\$Id.dpapi" -Encoding ascii     # DPAPI : lisible seulement par ce compte Windows, sur ce PC
  }
  if (-not $SansTest) {
    Write-Host 'Test de connexion au flux...'
    $ff = Get-Ffmpeg
    $u = Get-UrlRtsp ([pscustomobject]$cam)
    $p = Start-Process $ff -ArgumentList "-hide_banner -loglevel quiet $(if ($u -match '^rtsps?://') { '-rtsp_transport tcp -timeout 10000000' }) -i `"$u`" -t 2 -f null -" -WindowStyle Hidden -PassThru
    if (-not $p.WaitForExit(30000)) { $p.Kill(); $ok = $false } else { $ok = ($p.ExitCode -eq 0) }
    if (-not $ok) {
      if ($Utilisateur) { Remove-Item "$root\secrets\$Id.dpapi" -Force -ErrorAction SilentlyContinue }
      throw "Impossible de lire le flux (adresse, utilisateur, mot de passe, ou RTSP desactive dans la camera ?). Rien n'a ete ajoute. -SansTest pour ajouter quand meme."
    }
    Write-Host 'Flux lu correctement.'
  }
}
elseif ($Type -eq 'usb') {
  $ff = Get-Ffmpeg
  if (-not $Device) {
    $det = (& "$PSScriptRoot\Detecter-Cameras.ps1" -Json) | ConvertFrom-Json
    if (@($det.usb).Count -eq 1) { $Device = $det.usb[0].nom; if (-not $Audio -and $det.usb[0].micro) { Write-Host "Micro disponible : $($det.usb[0].micro) (ajouter -Audio pour l'enregistrer)" } }
    else { throw "Indiquer -Device avec le nom exact. Cameras detectees : $((@($det.usb) | ForEach-Object { $_.nom }) -join ' | ')" }
  }
  if ($Device -match '["\x00-\x1f]' -or ($Audio -and $Audio -match '["\x00-\x1f]')) { throw 'Nom de peripherique invalide.' }
  $essais = if ($Taille) { , @($Taille, $(if ($Fps) { $Fps } else { 30 })) } else { @(, @('1280x720', 30)) + @(, @('640x480', 30)) + @(, @('', 0)) }
  $retenu = $null
  foreach ($e in $essais) {
    $in = '-f dshow -rtbufsize 64M'; if ($e[0]) { $in += " -video_size $($e[0]) -framerate $($e[1])" }
    $dev = "video=$Device"; if ($Audio) { $dev += ":audio=$Audio" }
    Write-Host "Test de la camera USB ($(if ($e[0]) { "$($e[0]) a $($e[1]) i/s" } else { 'reglages par defaut' }))..."
    $p = Start-Process $ff -ArgumentList "-hide_banner -loglevel quiet $in -i `"$dev`" -t 2 -f null -" -WindowStyle Hidden -PassThru
    if (-not $p.WaitForExit(30000)) { $p.Kill(); continue }
    if ($p.ExitCode -eq 0) { $retenu = $e; break }
  }
  if (-not $retenu) { throw "Impossible d'ouvrir la camera '$Device' : debranchee ? utilisee par une autre application (Teams, OBS, Appareil photo...) ? acces a la camera refuse pour les applications de bureau (Parametres Windows > Confidentialite > Camera) ? Rien n'a ete ajoute." }
  $cam.device = $Device
  if ($Audio) { $cam.audio = $Audio }
  if ($retenu[0]) { $cam.taille = $retenu[0]; $cam.fps = [int]$retenu[1] }
  if ($DebitKbps -eq 1500) { $cam.debit_kbps = 2500 }
  Write-Host 'Camera ouverte correctement.'
}
elseif ($Type -eq 'android') {
  if ($NouvelEmulateur) {
    # Nouvel AVD vierge (meme modele que CameraAndroid) : OSAIO s'y connecte une seule fois, avec le compte de l'utilisateur
    $nouvel = 'Camera-' + $Id
    $src = "$root\avd\CameraAndroid.avd"; $dst = "$root\avd\$nouvel.avd"
    if (Test-Path $dst) { throw "L'AVD $nouvel existe deja." }
    New-Item -ItemType Directory $dst | Out-Null
    $conf = (Get-Content "$src\config.ini") -replace '^AvdId=.*', "AvdId=$nouvel" -replace '^avd.ini.displayname=.*', "avd.ini.displayname=$nouvel"
    $conf | Set-Content "$dst\config.ini" -Encoding ascii
    @("avd.ini.encoding=UTF-8", "path=$dst", "path.rel=avd\$nouvel.avd", "target=android-34") | Set-Content "$root\avd\$nouvel.ini" -Encoding ascii
    $Avd = $nouvel
    $ports = @($cfg.cameras | Where-Object { $_.port } | ForEach-Object { [int]$_.port }) + 5552
    $cam.port = ($ports | Measure-Object -Maximum).Maximum + 2
    $cam.ouvrir_osaio = $false      # tant que OSAIO n'est pas connecte ; passer a true (ou retirer la ligne) ensuite
  }
  if ($Avd) { $cam.avd = $Avd }
  if ($Crop) {
    if ($Crop -notmatch '^\d+,\d+,\d+,\d+$') { throw 'Crop : "x,y,largeur,hauteur" (ex. 640,0,640,360)' }
    $cam.crop = $Crop
  }
  if (-not $Avd -and -not $Crop) { throw 'Android : indiquer -NouvelEmulateur, ou -Avd <nom> (emulateur existant), ou -Crop pour partager l ecran de l emulateur existant.' }
  if ($Avd -and -not $cam.port) {
    $ex = $cfg.cameras | Where-Object { $_.type -eq 'android' -and ($_.avd -eq $Avd -or (-not $_.avd -and $Avd -eq 'CameraAndroid')) -and $_.port } | Select-Object -First 1
    if ($ex) { $cam.port = [int]$ex.port }
  }
}

$cfg.cameras = @($cfg.cameras) + [pscustomobject]$cam
Ecrire-Cameras $cfg
Write-Host "Camera '$Nom' ajoutee (id : $Id)."
& "$PSScriptRoot\Gerer-Cameras.ps1"
if ($Type -eq 'android') {
  Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$PSScriptRoot\Lancer-Camera.ps1"
  if ($NouvelEmulateur) { Write-Host "Etape suivante : .\Fenetre-Android.ps1 -Avd $Avd  (ouvre l'emulateur : connecter OSAIO, ajouter la camera, l'ouvrir en plein ecran)." }
}
Write-Host "Elle apparait dans le tableau de bord dans quelques secondes (onglet + mosaique)."
