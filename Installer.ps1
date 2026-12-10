# Installe Camera Surveillance dans CE dossier (rien n'est installe ailleurs que ce qui est indique plus bas).
#
#   .\Installer.ps1                         installation complete (avec emulateur Android pour les cameras "application")
#   .\Installer.ps1 -SansAndroid            cameras RTSP / USB seulement (aucun emulateur : ~110 Mo au lieu de ~7 Go)
#   .\Installer.ps1 -Verifier               ne telecharge rien : verifie les prerequis et les adresses de telechargement
#   .\Installer.ps1 -InstallerDependances   installe Python et FFmpeg avec winget s'ils manquent
#   .\Installer.ps1 -DemarrageAuto          tache planifiee : demarrage a l'ouverture de session + verification toutes les 5 min (votre compte, sans droits eleves)
#   .\Installer.ps1 -Dossier D:\Cameras     ou ranger enregistrements / exports (defaut : Videos\CameraSurveillance)
#
# Sources officielles uniquement, sommes de controle verifiees :
#   Android Emulator, platform-tools, image Android 14 Google Play : dl.google.com (SHA-1 du catalogue de Google)
#   MediaMTX : github.com/bluenviron/mediamtx, version epinglee, SHA-256 epingle dans ce script
# Aucun mot de passe, aucun compte : vous vous connecterez vous-meme dans l'application de votre camera.
[CmdletBinding()]
param(
  [string]$Dossier = "$env:USERPROFILE\Videos\CameraSurveillance",
  [switch]$SansAndroid,
  [switch]$Verifier,
  [switch]$InstallerDependances,
  [switch]$DemarrageAuto
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = $PSScriptRoot
Add-Type -AssemblyName System.IO.Compression.FileSystem

$MediaMtxVersion = '1.22.1'
$MediaMtxSha256  = '6e089bab90e6bc95ac1493665935c27c6f0c317df085785f14ed704c366b80a2'   # mediamtx_v1.22.1_windows_amd64.zip (checksums.sha256 officiel)
$MediaMtxUrl     = "https://github.com/bluenviron/mediamtx/releases/download/v$MediaMtxVersion/mediamtx_v${MediaMtxVersion}_windows_amd64.zip"
$AvdNom          = 'CameraAndroid'
$GoogleRepo      = 'https://dl.google.com/android/repository'

function Etape($t) { Write-Host "`n== $t" -ForegroundColor Cyan }
function Ok($t)    { Write-Host "   OK  $t" -ForegroundColor Green }
function Info($t)  { Write-Host "       $t" }
function Echec($t) { Write-Host "   ERREUR  $t" -ForegroundColor Red; exit 1 }

function Telecharger($url, $dest) {
  Info "telechargement : $url"
  & curl.exe -L --fail --silent --show-error --retry 3 -o $dest $url
  if ($LASTEXITCODE -ne 0) { Echec "telechargement impossible : $url" }
}
function VerifierSomme($fichier, $algo, $attendu) {
  $h = (Get-FileHash $fichier -Algorithm $algo).Hash
  if ($h -ne $attendu.ToUpper()) { Remove-Item $fichier -Force; Echec "somme $algo incorrecte pour $(Split-Path $fichier -Leaf) (attendu $attendu, obtenu $h). Fichier supprime, rien n'est installe." }
  Ok "somme $algo verifiee : $(Split-Path $fichier -Leaf)"
}
function Extraire($zip, $dest) {
  if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
  New-Item -ItemType Directory $dest -Force | Out-Null
  [IO.Compression.ZipFile]::ExtractToDirectory($zip, $dest)
}
# Catalogue Google : dernier paquet du canal stable (channel-0) pour ce chemin, archive Windows
function Paquet-Google($xmlUrl, $chemin, $os) {
  $f = Join-Path $env:TEMP "cs-$([IO.Path]::GetFileName($xmlUrl))"
  Telecharger $xmlUrl $f
  $x = New-Object Xml.XmlDocument; $x.Load($f)
  $best = $null
  foreach ($n in @($x.SelectNodes("//remotePackage[@path='$chemin']"))) {
    if ($n.channelRef.ref -ne 'channel-0') { continue }
    $v = [version]("{0}.{1}.{2}" -f [int]$n.revision.major, [int]$n.revision.minor, [int]$n.revision.micro)
    foreach ($a in $n.archives.archive) {
      if ($os -and $a.'host-os' -ne $os) { continue }
      if ($a.'host-arch' -and $a.'host-arch' -ne 'x64') { continue }
      if (-not $best -or $v -gt $best.V) { $best = [pscustomobject]@{ V = $v; Url = "$GoogleRepo/$(if ($xmlUrl -match 'sys-img') { 'sys-img/google_apis_playstore/' })$($a.complete.url)"; Sha1 = $a.complete.checksum.'#text'; Taille = [int64]$a.complete.size } }
    }
  }
  Remove-Item $f -Force -ErrorAction SilentlyContinue
  if (-not $best) { Echec "paquet Google introuvable : $chemin" }
  $best
}

# ---------------------------------------------------------------- 1) prerequis
Etape '1/6  Prerequis'
if (-not [Environment]::Is64BitOperatingSystem) { Echec 'Windows 64 bits requis.' }
if ([Environment]::OSVersion.Version.Major -lt 10) { Echec 'Windows 10 ou 11 requis.' }
Ok "Windows $([Environment]::OSVersion.Version) - PowerShell $($PSVersionTable.PSVersion)"

function Trouver-Python { $p = Get-Command pythonw, python -ErrorAction SilentlyContinue | Select-Object -First 1; if ($p) { & python -c 'import sys; print(sys.version_info >= (3,9))' 2>$null } }
. "$root\scripts\Commun.ps1"
$manque = @()
if ((Trouver-Python) -ne 'True') { $manque += @{ Nom = 'Python 3.9 ou plus'; Cmd = 'winget install --id Python.Python.3.12 -e' } }
if (-not (Get-Ffmpeg)) { $manque += @{ Nom = 'FFmpeg'; Cmd = 'winget install --id Gyan.FFmpeg.Essentials -e' } }
if ($manque.Count -gt 0) {
  foreach ($m in $manque) { Info "manque : $($m.Nom)   ->   $($m.Cmd)" }
  if ($InstallerDependances -and -not $Verifier) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { Echec 'winget introuvable : installez les elements ci-dessus a la main, puis relancez.' }
    foreach ($m in $manque) { Info "installation : $($m.Nom)"; Invoke-Expression "$($m.Cmd) --accept-package-agreements --accept-source-agreements" }
    Write-Host "`nOuvrez une NOUVELLE fenetre PowerShell (pour que Python / FFmpeg soient reconnus), puis relancez .\Installer.ps1" -ForegroundColor Yellow
    exit 0
  }
  if (-not $Verifier) { Echec 'Installez les elements manquants (commandes ci-dessus, ou relancez avec -InstallerDependances), puis relancez.' }
} else { Ok 'Python et FFmpeg presents' }

# ---------------------------------------------------------------- 2) MediaMTX
Etape "2/6  MediaMTX $MediaMtxVersion (diffusion du direct en local)"
if (Test-Path "$root\mediamtx\mediamtx.exe") { Ok 'deja installe' }
elseif ($Verifier) { & curl.exe -sI -L --fail -o NUL $MediaMtxUrl; if ($LASTEXITCODE -eq 0) { Ok "adresse joignable : $MediaMtxUrl" } else { Echec "adresse injoignable : $MediaMtxUrl" } }
else {
  $zip = Join-Path $env:TEMP "mediamtx-$MediaMtxVersion.zip"
  Telecharger $MediaMtxUrl $zip; VerifierSomme $zip 'SHA256' $MediaMtxSha256
  $tmp = Join-Path $env:TEMP 'cs-mediamtx'; Extraire $zip $tmp
  New-Item -ItemType Directory "$root\mediamtx" -Force | Out-Null
  Copy-Item "$tmp\mediamtx.exe" "$root\mediamtx\mediamtx.exe" -Force
  Copy-Item "$tmp\mediamtx.exe" "$root\kit-autre-pc\mediamtx.exe" -Force
  Remove-Item $zip, $tmp -Recurse -Force
  Ok 'mediamtx.exe installe (aussi dans kit-autre-pc pour partager une camera USB d''un autre PC)'
}

# ---------------------------------------------------------------- 3) Android
Etape '3/6  Emulateur Android (pour les cameras qui ne marchent qu''avec leur application)'
if ($SansAndroid) { Info 'ignore (-SansAndroid) : cameras RTSP / USB seulement' }
else {
  $sdk = "$root\sdk"
  $aEmu  = Paquet-Google "$GoogleRepo/repository2-3.xml" 'emulator' 'windows'
  $aPt   = Paquet-Google "$GoogleRepo/repository2-3.xml" 'platform-tools' 'windows'
  $aImg  = Paquet-Google "$GoogleRepo/sys-img/google_apis_playstore/sys-img2-3.xml" 'system-images;android-34;google_apis_playstore;x86_64' ''
  Info ("emulateur {0} ({1} Mo), platform-tools {2} ({3} Mo), image Android 14 Google Play r{4} ({5} Mo)" -f $aEmu.V, [int]($aEmu.Taille / 1MB), $aPt.V, [int]($aPt.Taille / 1MB), $aImg.V.Major, [int]($aImg.Taille / 1MB))
  if ($Verifier) { Ok 'catalogue Google lu ; rien n''est telecharge (-Verifier)' }
  else {
    $dispo = (Get-Item $root).PSDrive.Free
    if ($dispo -lt 12GB) { Echec "espace disque insuffisant sur le lecteur du dossier ($([int]($dispo/1GB)) Go libres ; il en faut environ 12 pendant l'installation)." }
    $t = Join-Path $env:TEMP 'cs-android'; New-Item -ItemType Directory $t -Force | Out-Null
    if (-not (Test-Path "$sdk\emulator\emulator.exe")) {
      $z = "$t\emulator.zip"; Telecharger $aEmu.Url $z; VerifierSomme $z 'SHA1' $aEmu.Sha1
      Extraire $z "$t\x-emulator"; New-Item -ItemType Directory $sdk -Force | Out-Null
      if (Test-Path "$sdk\emulator") { Remove-Item "$sdk\emulator" -Recurse -Force }
      Move-Item "$t\x-emulator\emulator" "$sdk\emulator"; Remove-Item $z, "$t\x-emulator" -Recurse -Force
    } else { Ok 'emulateur deja installe' }
    if (-not (Test-Path "$sdk\platform-tools\adb.exe")) {
      $z = "$t\pt.zip"; Telecharger $aPt.Url $z; VerifierSomme $z 'SHA1' $aPt.Sha1
      Extraire $z "$t\x-pt"; if (Test-Path "$sdk\platform-tools") { Remove-Item "$sdk\platform-tools" -Recurse -Force }
      Move-Item "$t\x-pt\platform-tools" "$sdk\platform-tools"; Remove-Item $z, "$t\x-pt" -Recurse -Force
    } else { Ok 'platform-tools deja installe' }
    $imgDir = "$sdk\system-images\android-34\google_apis_playstore\x86_64"
    if (-not (Test-Path "$imgDir\system.img")) {
      $z = "$t\img.zip"; Telecharger $aImg.Url $z; VerifierSomme $z 'SHA1' $aImg.Sha1
      Extraire $z "$t\x-img"; New-Item -ItemType Directory (Split-Path $imgDir) -Force | Out-Null
      if (Test-Path $imgDir) { Remove-Item $imgDir -Recurse -Force }
      Move-Item "$t\x-img\x86_64" $imgDir; Remove-Item $z, "$t\x-img" -Recurse -Force
    } else { Ok 'image Android deja installee' }
    Remove-Item $t -Recurse -Force -ErrorAction SilentlyContinue

    Etape "4/6  Appareil virtuel $AvdNom"
    $avdIni = "$root\avd\$AvdNom.ini"
    if (Test-Path $avdIni) { Ok 'deja cree' }
    else {
      New-Item -ItemType Directory "$root\avd\$AvdNom.avd", "$root\userhome" -Force | Out-Null
      Copy-Item "$root\modeles\CameraAndroid-config.ini" "$root\avd\$AvdNom.avd\config.ini"
      "avd.ini.encoding=UTF-8`r`npath=$root\avd\$AvdNom.avd`r`npath.rel=avd\$AvdNom.avd`r`ntarget=android-34`r`n" | Set-Content $avdIni -Encoding ascii
      Ok "appareil $AvdNom cree (1280x720 paysage, 2 vCPU, 2 Go de RAM, sans camera/GPS/capteurs)"
    }
    $env:ANDROID_SDK_ROOT = $sdk; $env:ANDROID_AVD_HOME = "$root\avd"; $env:ANDROID_USER_HOME = "$root\userhome"; $env:ANDROID_EMULATOR_HOME = "$root\userhome"
    $acc = (& "$sdk\emulator\emulator.exe" -accel-check 2>&1 | Out-String).Trim()
    if ($acc -match 'is installed and usable|ACCEL.*OK|usable') { Ok 'acceleration materielle disponible' }
    else { Write-Host "   ATTENTION  acceleration materielle non confirmee :`n   $acc`n   Activez la virtualisation dans le BIOS et la fonctionnalite Windows 'Plateforme de l'hyperviseur Windows' (Panneau de configuration > Fonctionnalites Windows), redemarrez, puis relancez ce script." -ForegroundColor Yellow }
  }
}

# ---------------------------------------------------------------- 5) configuration
Etape '5/6  Configuration (cameras.json)'
if ($Verifier) { Info "dossier des enregistrements prevu : $Dossier" }
elseif (Test-Path "$root\cameras.json") { Ok 'cameras.json existe deja : conserve tel quel' }
else {
  $cams = @()
  if (-not $SansAndroid) { $cams += [ordered]@{ id = 'osaio'; nom = 'Camera (application Android)'; type = 'android'; actif = $true; retention_hours = 48; debit_kbps = 1500; avd = $AvdNom; port = 5554 } }
  $cfg = [ordered]@{ dossier_enregistrements = "$Dossier\Enregistrements"; dossier_exports = "$Dossier\Exports"; dossier_cache = "$Dossier\Cache"; min_free_gb = 20; cameras = $cams }
  foreach ($d in $cfg.dossier_enregistrements, $cfg.dossier_exports, $cfg.dossier_cache) { New-Item -ItemType Directory $d -Force | Out-Null }
  ($cfg | ConvertTo-Json -Depth 6) | Set-Content "$root\cameras.json" -Encoding UTF8
  Ok "cameras.json cree ; enregistrements dans $Dossier"
}

# ---------------------------------------------------------------- 6) raccourci, demarrage
Etape '6/6  Raccourci et demarrage'
if ($Verifier) { Info 'ignore (-Verifier)' }
else {
  $lnk = "$([Environment]::GetFolderPath('Desktop'))\Camera Surveillance.lnk"
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
  $s.TargetPath = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
  $s.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$root\scripts\Lancer-Camera.ps1`""
  $s.WorkingDirectory = $root; $s.Description = 'Demarre la surveillance (enregistrement en boucle + tableau de bord)'
  if (-not $SansAndroid) { $s.IconLocation = "$root\sdk\emulator\emulator.exe,0" }
  $s.Save(); Ok "raccourci cree sur le Bureau : Camera Surveillance"
  if ($DemarrageAuto) {
    # conhost --headless : aucune fenetre ne clignote lors de la verification periodique
    $a = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$root\scripts\Lancer-Camera.ps1`" -Veille"
    $tr = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME; $tr.Delay = 'PT30S'
    $pr = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName 'Camera-Surveillance-Demarrage' -Action $a -Trigger @($tr, (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 5))) -Principal $pr -Force | Out-Null
    Ok 'tache planifiee creee : demarrage a l''ouverture de session, puis verification toutes les 5 minutes (relance ce qui est tombe)'
  } else { Info 'demarrage automatique non active (relancez avec -DemarrageAuto pour l''activer)' }
}

Write-Host "`n=== Installation terminee ===" -ForegroundColor Green
if ($Verifier) { Write-Host 'Mode -Verifier : rien n''a ete installe.' }
elseif ($SansAndroid) {
  Write-Host "Suite : double-clic sur le raccourci 'Camera Surveillance' ; dans le tableau de bord, bouton '+ Camera' (recherche automatique, RTSP, USB)."
} else {
  Write-Host "Suite (une seule fois) :"
  Write-Host "  1. .\scripts\Fenetre-Android.ps1      -> ouvre l'emulateur avec fenetre (premier demarrage : 1 a 3 minutes)"
  Write-Host "  2. Dans l'emulateur : Play Store -> installez l'application de votre camera, connectez-vous (VOTRE compte), affichez la camera en plein ecran."
  Write-Host "  3. Fermez la fenetre, puis double-clic sur le raccourci 'Camera Surveillance' : enregistrement et tableau de bord demarrent en arriere-plan."
}
