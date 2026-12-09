# Demarre le systeme camera : emulateurs Android (un par AVD utilise, EN ARRIERE-PLAN), OSAIO, enregistrement de chaque camera,
# serveur du tableau de bord. Les cameras RTSP n'ont pas besoin d'emulateur.
# Par defaut : sans fenetre Android (fermer une fenetre n'arrete donc plus rien) et ouvre le tableau de bord.
# -Fenetre : emulateur(s) avec fenetre (reglages OSAIO, connexion) ; voir Fenetre-Android.ps1.
param([switch]$Fenetre, [switch]$Silencieux)   # -Silencieux : ne pas ouvrir la fenetre du tableau de bord (demarrage automatique a l'ouverture de session)
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot\Commun.ps1"
$root = $script:Racine
$env:ANDROID_SDK_ROOT = "$root\sdk"; $env:ANDROID_AVD_HOME = "$root\avd"
$env:ANDROID_USER_HOME = "$root\userhome"; $env:ANDROID_EMULATOR_HOME = "$root\userhome"
$adb = "$root\sdk\platform-tools\adb.exe"
$pkg = 'com.afar.osaio'
$cfg = Lire-Cameras
$emus = @(Get-Emulateurs $cfg)

# 1) Emulateurs Android (seulement si une camera de type android est active)
foreach ($e in $emus) {
  $deja = Get-CimInstance Win32_Process -Filter "Name like 'qemu-system-x86_64%'" | Where-Object { $_.CommandLine -match "-avd $($e.Avd)(\s|$)" }
  if (-not $deja) {
    $a = @('-avd', $e.Avd, '-port', $e.Port, '-no-metrics', '-no-boot-anim', '-gpu', 'host')   # GPU de la carte graphique (sans fenetre, le defaut serait le rendu logiciel)
    if (-not $Fenetre) { $a += '-no-window' }
    Start-Process "$root\sdk\emulator\emulator.exe" -WindowStyle $(if ($Fenetre) { 'Normal' } else { 'Hidden' }) -ArgumentList $a `
        -RedirectStandardOutput "$root\emu-$($e.Avd).out.log" -RedirectStandardError "$root\emu-$($e.Avd).err.log"
  }
}

# 2) Serveur du tableau de bord (127.0.0.1:8765) ; MediaMTX est demarre par les enregistreurs
if (-not (Get-NetTCPConnection -State Listen -LocalPort 8765 -ErrorAction SilentlyContinue)) {
  $py = (Get-Command pythonw -ErrorAction SilentlyContinue).Source; if (-not $py) { $py = (Get-Command python).Source }
  Start-Process $py -ArgumentList '-I', "$root\dashboard\serveur.py" -WindowStyle Hidden
}

# 3) Enregistrement en boucle de chaque camera active (un mutex par camera ; ils attendent l'emulateur si besoin)
& "$PSScriptRoot\Gerer-Cameras.ps1"

# 4) Fenetre : tableau de bord (par defaut) ou placement de la fenetre Android
if ($Fenetre) { Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"$PSScriptRoot\Placer-Fenetre.ps1" }
elseif (-not $Silencieux) { Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"$PSScriptRoot\Ouvrir-Historique.ps1" }

# 5) Par emulateur : attente du demarrage d'Android, affichage paysage fixe, OSAIO, ouverture de la camera
function Get-Top($s) { (& $adb -s $s shell dumpsys activity activities 2>$null | Select-String 'topResumedActivity' | Select-Object -First 1 | ForEach-Object { $_.Line }) }
function Get-Largeur($s) { $l = (& $adb -s $s shell dumpsys activity activities 2>$null | Select-String 'mAppBounds=Rect' | Select-Object -First 1 | ForEach-Object { $_.Line }); if ($l -match '- (\d+), (\d+)\)') { [int]$Matches[1] } else { 0 } }

foreach ($e in $emus) {
  $s = $e.Serial
  $t = Get-Date
  do { Start-Sleep 2; $b = (& $adb -s $s shell getprop sys.boot_completed 2>$null) } until ($b -match '1' -or ((Get-Date) - $t).TotalSeconds -gt 180)
  if ($b -notmatch '1') { continue }
  & $adb -s $s shell wm set-ignore-orientation-request true | Out-Null
  & $adb -s $s shell settings put system accelerometer_rotation 0 | Out-Null
  & $adb -s $s shell settings put system user_rotation 0 | Out-Null
  # Ouverture automatique de la camera seulement si une camera de cet emulateur n'est pas decoupee dans une mosaique ("crop")
  # et ne demande pas "ouvrir_osaio": false. Sinon, on se contente d'ouvrir OSAIO (a regler une fois a la main).
  $auto = @($e.Cameras | Where-Object { -not $_.crop -and $_.ouvrir_osaio -ne $false }).Count -gt 0
  & $adb -s $s shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 | Out-Null
  if (-not $auto) { continue }
  $fin = (Get-Date).AddSeconds(120)
  while ((Get-Date) -lt $fin) {
    $top = Get-Top $s
    if ($top -match 'YRXLivePlayerActivity') {
      Start-Sleep 5
      if ((Get-Largeur $s) -lt 1000) { & $adb -s $s shell input tap 833 458 | Out-Null }   # bouton plein ecran (affichage portrait)
      break
    }
    if ($top -match 'YRAutoReactActivity') {
      & $adb -s $s shell rm -f /sdcard/ui.xml | Out-Null
      & $adb -s $s shell uiautomator dump /sdcard/ui.xml 2>&1 | Out-Null
      $x = (& $adb -s $s exec-out cat /sdcard/ui.xml) -join "`n"
      if ($x -match 'yrhome_panel_camera_close_button:ta"[^>]*?bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"') {
        $cx = [int](([int]$Matches[1] + [int]$Matches[3]) / 2); $cy = [int](([int]$Matches[2] + [int]$Matches[4]) / 2)
        & $adb -s $s shell input tap $cx $cy | Out-Null
        Start-Sleep 6; continue
      }
    }
    Start-Sleep 3
  }
}
