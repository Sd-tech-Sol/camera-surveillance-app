# Fonctions communes (chargees par les autres scripts avec : . "$PSScriptRoot\Commun.ps1").
# Registre des cameras : ..\cameras.json (aucun mot de passe dedans ; voir README).
# Windows PowerShell 5.1 lance depuis PowerShell 7 herite de ses chemins de modules (incompatibles) : on repart des chemins systeme.
if ($PSVersionTable.PSVersion.Major -lt 6) {
  $env:PSModulePath = (@([Environment]::GetEnvironmentVariable('PSModulePath', 'User'), [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')) | Where-Object { $_ }) -join ';'
}
$script:Racine = Split-Path -Parent $PSScriptRoot
$script:FichierCameras = "$script:Racine\cameras.json"

function Lire-Cameras {
  $c = Get-Content $script:FichierCameras -Raw -Encoding UTF8 | ConvertFrom-Json
  foreach ($cam in $c.cameras) {
    if ($cam.id -notmatch '^[a-z0-9_-]{1,32}$') { throw "Identifiant de camera invalide : $($cam.id)" }
  }
  $c
}

function Ecrire-Cameras($c) {
  $tmp = "$script:FichierCameras.tmp"
  ($c | ConvertTo-Json -Depth 6) | Set-Content $tmp -Encoding UTF8
  Move-Item $tmp $script:FichierCameras -Force
}

# Emulateurs Android a demarrer : un par AVD distinct utilise par une camera active de type android.
# Port console : celui de la camera (champ "port"), sinon 5554 + 2 x rang. Serial adb = emulator-<port>.
function Get-Emulateurs($c) {
  $liste = @(); $rang = 0
  foreach ($cam in @($c.cameras | Where-Object { $_.actif -and $_.type -eq 'android' })) {
    $avd = if ($cam.avd) { [string]$cam.avd } else { 'CameraAndroid' }
    $e = $liste | Where-Object { $_.Avd -eq $avd }
    if (-not $e) {
      $port = if ($cam.port) { [int]$cam.port } else { 5554 + 2 * $rang }
      $e = [pscustomobject]@{ Avd = $avd; Port = $port; Serial = "emulator-$port"; Cameras = @() }
      $liste += $e; $rang++
    }
    $e.Cameras += $cam
  }
  $liste
}

function Get-Serial($cam) {
  if ($cam.serial) { return [string]$cam.serial }
  if ($cam.port) { return "emulator-$($cam.port)" }
  'emulator-5554'
}

function Get-Ffmpeg {
  $ff = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source
  if (-not $ff) { $ff = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1).FullName }
  $ff
}

# Mot de passe d'une camera RTSP : chiffre avec DPAPI (lie a CE compte Windows), fichier secrets\<id>.dpapi.
function Get-UrlRtsp($cam) {
  $u = [Uri]$cam.url
  if (-not $cam.utilisateur) { return $cam.url }
  $f = "$script:Racine\secrets\$($cam.id).dpapi"
  if (-not (Test-Path $f)) { throw "Mot de passe de la camera $($cam.id) introuvable (relancer Ajouter-Camera.ps1)." }
  $sec =(Get-Content $f -Raw).Trim() | ConvertTo-SecureString
  $mdp = [Net.NetworkCredential]::new('', $sec).Password
  $port = if ($u.Port -gt 0) { ":$($u.Port)" } else { '' }
  "$($u.Scheme)://$([Uri]::EscapeDataString($cam.utilisateur)):$([Uri]::EscapeDataString($mdp))@$($u.Host)$port$($u.PathAndQuery)"
}

function Recorder-Actif($id) {
  $m = $null
  if ([Threading.Mutex]::TryOpenExisting("Local\CameraSurveillance-$id", [ref]$m)) { $m.Dispose(); return $true }
  $false
}
