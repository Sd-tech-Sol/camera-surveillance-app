# A lancer sur l'AUTRE PC (celui ou la camera USB est branchee) : partage la camera sur le reseau local en RTSP, protege par mot de passe.
# Necessite FFmpeg :  winget install Gyan.FFmpeg.Essentials   (puis rouvrir PowerShell)
#
#   .\Partager-Camera.ps1 -Lister                      -> noms des cameras et micros
#   .\Partager-Camera.ps1 -Camera "Nom de la camera"   -> demarre le partage (laisser la fenetre ouverte, ou voir LISEZMOI.txt)
#   options : -Micro "Nom du micro"  -Port 8554  -Chemin camera  -Taille 1280x720  -Fps 30  -DebitKbps 2500
#             -OuvrirPareFeu  (ajoute UNE regle entrante : ce port, reseau local seulement ; demande l'accord et les droits administrateur)
#             -NouveauMotDePasse  (change le mot de passe)
#
# Le mot de passe est genere au premier lancement et affiche UNE seule fois ; seule son empreinte (SHA-256) est gardee sur ce PC.
# Le flux n'est PAS chiffre : reseau local de confiance seulement, ne jamais l'exposer sur Internet (pas de redirection de port).
param(
  [string]$Camera, [string]$Micro, [int]$Port = 8554, [string]$Chemin = 'camera',
  [string]$Taille = '1280x720', [int]$Fps = 30, [int]$DebitKbps = 2500,
  [switch]$Lister, [switch]$OuvrirPareFeu, [switch]$NouveauMotDePasse,
  [switch]$Essai          # source de test (mire) a la place d'une camera, pour verifier le montage
)
$ErrorActionPreference = 'Stop'
$ici = $PSScriptRoot
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ff = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source
if (-not $ff) { $ff = (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1).FullName }
if (-not $ff) { throw 'FFmpeg introuvable : winget install Gyan.FFmpeg.Essentials (puis rouvrir PowerShell).' }

if ($Lister) {
  & $ff -hide_banner -list_devices true -f dshow -i dummy 2>&1 | ForEach-Object { $_.ToString() } | Where-Object { $_ -match '\((video|audio)\)' } | ForEach-Object { $_ -replace '^\[[^\]]+\]\s*', '' }
  return
}
if (-not $Camera -and -not $Essai) { throw 'Indiquer -Camera "nom" (voir -Lister).' }
if ($Camera -match '["\x00-\x1f]' -or $Micro -match '["\x00-\x1f]') { throw 'Nom invalide.' }
if ($Chemin -notmatch '^[a-zA-Z0-9_-]{1,32}$') { throw 'Chemin : lettres, chiffres, - et _ seulement.' }

# --- mot de passe : genere une fois, seule l'empreinte SHA-256 est conservee
$fichierEmpreinte = "$ici\partage-empreinte.txt"
if ($NouveauMotDePasse -or -not (Test-Path $fichierEmpreinte)) {
  $o = New-Object byte[] 12; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($o)
  $mdp = ([Convert]::ToBase64String($o)).Replace('+', 'A').Replace('/', 'B').Replace('=', '')
  $h = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($mdp))
  [Convert]::ToBase64String($h) | Set-Content $fichierEmpreinte -Encoding ascii
  Write-Host ''
  Write-Host "  MOT DE PASSE DE LA CAMERA (affiche une seule fois, a noter) : $mdp" -ForegroundColor Yellow
  Write-Host '  Utilisateur : camera'
  Write-Host ''
}
$empreinte = (Get-Content $fichierEmpreinte -Raw).Trim()

# --- configuration MediaMTX : lecture avec mot de passe depuis le reseau ; publication seulement depuis ce PC
@"
logLevel: warn
api: no
metrics: no
pprof: no
playback: no
rtmp: no
moq: no
srt: no
webrtc: no
hls: no
rtsp: yes
rtspAddress: :$Port
rtspTransports: [tcp]
authMethod: internal
authInternalUsers:
- user: any
  ips: ['127.0.0.1', '::1']
  permissions:
  - action: publish
- user: camera
  pass: sha256:$empreinte
  permissions:
  - action: read
paths:
  all_others:
"@ | Set-Content "$ici\mediamtx-partage.yml" -Encoding ascii

# --- pare-feu : une regle, ce port, reseau local seulement (seulement si demande ET accepte)
$nomRegle = "Partage camera RTSP $Port"
if ($OuvrirPareFeu) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { throw 'Relancer PowerShell en administrateur pour -OuvrirPareFeu (ou executer la commande affichee plus bas).' }
  $rep = Read-Host "Ajouter la regle de pare-feu entrante '$nomRegle' (TCP $Port, reseau local seulement) ? (o/N)"
  if ($rep -match '^[oOyY]') {
    if (-not (Get-NetFirewallRule -DisplayName $nomRegle -ErrorAction SilentlyContinue)) {
      New-NetFirewallRule -DisplayName $nomRegle -Direction Inbound -Protocol TCP -LocalPort $Port -RemoteAddress LocalSubnet -Profile Private -Action Allow | Out-Null
    }
    Write-Host 'Regle ajoutee.'
  }
} elseif (-not (Get-NetFirewallRule -DisplayName $nomRegle -ErrorAction SilentlyContinue)) {
  Write-Host "Pare-feu : si l'autre PC n'arrive pas a se connecter, executer en administrateur :" -ForegroundColor Cyan
  Write-Host "  New-NetFirewallRule -DisplayName '$nomRegle' -Direction Inbound -Protocol TCP -LocalPort $Port -RemoteAddress LocalSubnet -Profile Private -Action Allow"
}

# --- demarrage
if (-not (Get-Process mediamtx -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq "$ici\mediamtx.exe" })) {
  Start-Process "$ici\mediamtx.exe" -ArgumentList "`"$ici\mediamtx-partage.yml`"" -WindowStyle Hidden -WorkingDirectory $ici
  Start-Sleep 2
}
$ip = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1).IPv4Address.IPAddress
Write-Host "Adresse a donner au PC de surveillance :  rtsp://${ip}:${Port}/$Chemin   (utilisateur : camera)" -ForegroundColor Green
Write-Host 'Partage en cours. Ctrl+C pour arreter. Si la camera est debranchee, il reprend tout seul quand elle revient.'

$nvenc = $false
& $ff -hide_banner -loglevel error -f lavfi -i nullsrc=s=256x256 -c:v h264_nvenc -frames:v 1 -f null - 2>$null; if ($LASTEXITCODE -eq 0) { $nvenc = $true }
$enc = if ($nvenc) { "-c:v h264_nvenc -preset p4 -b:v ${DebitKbps}k -maxrate ${DebitKbps}k -g 60 -pix_fmt yuv420p" } else { "-c:v libx264 -preset veryfast -tune zerolatency -b:v ${DebitKbps}k -maxrate ${DebitKbps}k -g 60 -pix_fmt yuv420p" }
while ($true) {
  if ($Essai) { $entree = "-re -f lavfi -i testsrc2=size=$Taille`:rate=$Fps"; $son = '' }
  else {
    $dev = "video=$Camera"; if ($Micro) { $dev += ":audio=$Micro" }
    $entree = "-f dshow -rtbufsize 256M -video_size $Taille -framerate $Fps -i `"$dev`""
    $son = if ($Micro) { '-c:a aac -b:a 96k' } else { '' }
  }
  $p = Start-Process $ff -ArgumentList "-hide_banner -loglevel error $entree $enc $son -f rtsp -rtsp_transport tcp rtsp://127.0.0.1:$Port/$Chemin" -WindowStyle Hidden -PassThru
  $p.WaitForExit()
  Start-Sleep 10
}
