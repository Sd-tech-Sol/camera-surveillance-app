# Ouvre le tableau de bord (demarre le serveur local et MediaMTX si besoin).
$root = Split-Path -Parent $PSScriptRoot
if (-not (Get-NetTCPConnection -State Listen -LocalPort 8765 -ErrorAction SilentlyContinue)) {
  $py = (Get-Command pythonw -ErrorAction SilentlyContinue).Source; if (-not $py) { $py = (Get-Command python).Source }
  Start-Process $py -ArgumentList '-I', "`"$root\dashboard\serveur.py`"" -WindowStyle Hidden
}
if (-not (Get-Process mediamtx -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$root\*" })) {
  Start-Process "$root\mediamtx\mediamtx.exe" -ArgumentList "`"$root\mediamtx\mediamtx-camera.yml`"" -WindowStyle Hidden -WorkingDirectory "$root\mediamtx"
}
for ($i = 0; $i -lt 20 -and -not (Get-NetTCPConnection -State Listen -LocalPort 8765 -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
if (Get-Process msedge -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -match 'Surveillance cam.ras' }) { exit 0 }   # deja ouvert
$edge = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
if (-not (Test-Path $edge)) { $edge = "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe" }
Start-Process $edge -ArgumentList '--app=http://127.0.0.1:8765/', '--window-size=1280,860', "--user-data-dir=$root\userhome\edge-historique", '--no-first-run', '--disable-features=msEdgeSidebarV2'

