# Ouvre la fenetre Android (pour utiliser OSAIO : reglages, connexion, mise a jour...).
# L'emulateur redemarre AVEC fenetre ; a la fermeture de la fenetre, le mode arriere-plan est relance automatiquement
# (enregistrement et tableau de bord reprennent). -Avd : quel emulateur (defaut CameraAndroid).
param([string]$Avd = 'CameraAndroid')
. "$PSScriptRoot\Commun.ps1"
$root = $script:Racine
$env:ANDROID_USER_HOME = "$root\userhome"
$adb = "$root\sdk\platform-tools\adb.exe"
$emu = @(Get-Emulateurs (Lire-Cameras)) | Where-Object { $_.Avd -eq $Avd } | Select-Object -First 1
$port = if ($emu) { $emu.Port } else { 5554 }
function Procs { Get-CimInstance Win32_Process -Filter "Name like 'qemu-system-x86_64%'" | Where-Object { $_.CommandLine -match "-avd $Avd(\s|$)" } }
# 1) arret propre de cet emulateur (les autres continuent)
if (Procs) {
  & $adb -s "emulator-$port" emu kill | Out-Null
  $t = Get-Date; while ((Procs) -and ((Get-Date) - $t).TotalSeconds -lt 60) { Start-Sleep 2 }
  Procs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
# 2) emulateur avec fenetre
Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"$PSScriptRoot\Lancer-Camera.ps1",'-Fenetre'
$t = Get-Date; while (-not (Procs) -and ((Get-Date) - $t).TotalSeconds -lt 120) { Start-Sleep 2 }
# 3) attente de la fermeture de la fenetre, puis retour en arriere-plan
while (Procs) { Start-Sleep 3 }
Start-Sleep 5
Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"$PSScriptRoot\Lancer-Camera.ps1"
