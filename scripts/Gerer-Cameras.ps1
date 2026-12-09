# Demarre l'enregistrement de chaque camera active qui n'en a pas deja un (un script Enregistrer-Camera.ps1 par camera).
. "$PSScriptRoot\Commun.ps1"
$c = Lire-Cameras
foreach ($cam in @($c.cameras | Where-Object { $_.actif })) {
  if (-not (Recorder-Actif $cam.id)) {
    Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"$PSScriptRoot\Enregistrer-Camera.ps1",'-Id',$cam.id
  }
}
