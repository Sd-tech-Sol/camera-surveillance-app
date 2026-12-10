# Enregistrement en boucle d'UNE camera (-Id) vers <dossier_enregistrements>\<id>\ (cameras.json) (fichiers de 10 min, les plus vieux supprimes).
# Types : android (ecran d'un emulateur ou OSAIO affiche la camera) et rtsp (flux RTSP lu directement par FFmpeg, sans emulateur).
# Aucun mot de passe en clair : celui d'une camera RTSP est chiffre (DPAPI) dans secrets\<id>.dpapi et n'existe en clair qu'en memoire.
param(
  [Parameter(Mandatory)][string]$Id,
  [int]$SegmentSecondes = 600      # un fichier = 10 minutes
)
. "$PSScriptRoot\Commun.ps1"
$root = $script:Racine
$cfg = Lire-Cameras
$cam = $cfg.cameras | Where-Object { $_.id -eq $Id }
if (-not $cam) { exit 2 }
$mutex = New-Object Threading.Mutex($false, "Local\CameraSurveillance-$Id")
if (-not $mutex.WaitOne(0)) { exit 0 }     # deja en cours
$env:ANDROID_USER_HOME = "$root\userhome"
$adb = "$root\sdk\platform-tools\adb.exe"
$ff  = Get-Ffmpeg
$racineEnreg = $cfg.dossier_enregistrements
$Dossier = "$racineEnreg\$Id"
New-Item -ItemType Directory $Dossier -Force | Out-Null
$log = "$racineEnreg\enregistrement.log"
function Log($m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [$Id] $m" | Add-Content $log }

function Retrouver-Camera {
  # La camera a peut-etre change d'adresse IP (routeur, demenagement) : on la retrouve par son adresse MAC et on met cameras.json a jour.
  try {
    $c0 = Lire-Cameras; $me = $c0.cameras | Where-Object { $_.id -eq $Id }
    if (-not $me -or -not $me.mac -or $me.url -notmatch '^(?<pre>rtsps?://|https?://)(?<h>[^/:@]+)(?<suite>.*)$') { return }
    $pre = $Matches.pre; $h = $Matches.h; $suite = $Matches.suite
    $ip = $null
    foreach ($tour in 1, 2) {
      $l = (arp -a) | Where-Object { $_ -match '^\s*(\d+\.\d+\.\d+\.\d+)\s+([0-9a-f]{2}(-[0-9a-f]{2}){5})\s' -and $Matches[2] -eq $me.mac }
      $l = @($l); if ($l.Count -gt 0 -and ($l[0] -match '^\s*(\d+\.\d+\.\d+\.\d+)')) { $ip = $Matches[1]; break }
      if ($tour -eq 1) {
        # reveille la table ARP : ping rapide du reseau du PC qui contient l'ancienne adresse
        $base = ($h -replace '\.\d+$', '.')
        if ($base -notmatch '^(10|192\.168|172\.(1[6-9]|2\d|3[01]))\.') { return }
        $tasks = 1..254 | ForEach-Object { (New-Object Net.NetworkInformation.Ping).SendPingAsync("$base$_", 300) }
        try { [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($tasks), 8000) } catch {}
      }
    }
    if ($ip -and $ip -ne $h) {
      $me.url = "$pre$ip$suite"; Ecrire-Cameras $c0
      Log "Adresse de la camera retrouvee par son adresse MAC : $h -> $ip"
    }
  } catch { Log "Recherche de la camera par MAC impossible : $($_.Exception.Message)" }
}
function Etat-Enregistrement {
  # "nom|taille reelle" du fichier le plus recent de la camera (le nom contient l'heure : tri par nom).
  $f = Get-ChildItem $Dossier -Filter 'cam_*.mkv' -File | Sort-Object Name | Select-Object -Last 1
  if (-not $f) { return '' }
  try { $s = [IO.File]::Open($f.FullName, 'Open', 'Read', 'ReadWrite'); try { "$($f.Name)|$($s.Length)" } finally { $s.Dispose() } }
  catch { "$($f.Name)|$($f.Length)" }
}
function Config-Courante {
  try { $c = Lire-Cameras; return @{ Cfg = $c; Cam = ($c.cameras | Where-Object { $_.id -eq $Id }) } } catch { return @{ Cfg = $cfg; Cam = $cam } }
}

function Purger {
  # Duree de conservation (par camera) et reserve de disque : cameras.json, reglables dans le tableau de bord.
  $cc = Config-Courante; $c = $cc.Cfg
  $ret = if ($cc.Cam.retention_hours -ge 1) { [int]$cc.Cam.retention_hours } else { 48 }
  $min = if ($c.min_free_gb -ge 1) { [int]$c.min_free_gb } else { 100 }
  $limite = (Get-Date).AddHours(-$ret)
  Get-ChildItem $Dossier -Filter 'cam_*.mkv' -File | Where-Object { $_.LastWriteTime -lt $limite } | Remove-Item -Force -ErrorAction SilentlyContinue
  # Disque presque plein : on supprime d'abord le fichier le plus ancien, toutes cameras confondues
  $lecteur = (Get-Item $racineEnreg).PSDrive
  while ((Get-PSDrive $lecteur.Name).Free / 1GB -lt $min) {
    $plusVieux = Get-ChildItem $racineEnreg -Recurse -Filter 'cam_*.mkv' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -First 1
    if (-not $plusVieux -or $plusVieux.LastWriteTime -gt (Get-Date).AddMinutes(-30)) { break }
    Log "Disque presque plein : suppression de $($plusVieux.FullName)"; Remove-Item -LiteralPath $plusVieux.FullName -Force
  }
}

function Assurer-MediaMtx {
  if (-not (Get-Process mediamtx -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$root\*" })) {
    Start-Process "$root\mediamtx\mediamtx.exe" -ArgumentList "`"$root\mediamtx\mediamtx-camera.yml`"" -WindowStyle Hidden -WorkingDirectory "$root\mediamtx"
    Start-Sleep 2
  }
}

function Arreter-Arbre($p) { & taskkill /T /F /PID $p.Id 2>&1 | Out-Null }

# Encodage H.264 pour les sources qui ne sont pas deja en H.264 (webcam USB, flux MJPEG) : carte graphique NVIDIA si disponible, sinon processeur
$script:nvenc = $null
function Encodage($debit) {
  if ($null -eq $script:nvenc) {
    & $ff -hide_banner -loglevel error -f lavfi -i nullsrc=s=256x256 -c:v h264_nvenc -frames:v 1 -f null - 2>$null
    $script:nvenc = ($LASTEXITCODE -eq 0)
  }
  if ($script:nvenc) { "-c:v h264_nvenc -preset p4 -b:v ${debit}k -maxrate ${debit}k -g 60 -pix_fmt yuv420p" }
  else { "-c:v libx264 -preset veryfast -tune zerolatency -b:v ${debit}k -maxrate ${debit}k -g 60 -pix_fmt yuv420p" }
}
function Nom-Valide($s) { $s -and $s.Length -le 120 -and $s -notmatch '["\x00-\x1f]' }

Log "Demarrage (type $($cam.type), conservation $($cam.retention_hours) h)"
$sortieFichiers = "$Dossier\cam_%Y%m%d_%H%M%S.mkv"
while ($true) {
  $cc = Config-Courante
  if (-not $cc.Cam -or -not $cc.Cam.actif) { Log 'Camera desactivee : arret'; break }
  $cam = $cc.Cam
  Purger
  Assurer-MediaMtx
  $rtspLocal = "rtsp://127.0.0.1:18554/$Id"
  $debit = if ($cam.debit_kbps -ge 200) { [int]$cam.debit_kbps } else { 1500 }

  if ($cam.type -eq 'android') {
    $serial = Get-Serial $cam
    $etat = & $adb -s $serial get-state 2>$null
    if ($etat -ne 'device' -or ((& $adb -s $serial shell getprop sys.boot_completed 2>$null) -notmatch '1')) { Start-Sleep 10; continue }
    $taille = if ($cam.taille) { [string]$cam.taille } else { '1280x720' }
    # Fichier .cmd temporaire (sans identifiant) : le pipe adb | ffmpeg demande cmd.exe, et le % de strftime doit y etre double
    $lot = "$env:TEMP\camsurv-$Id.cmd"
    $sortie = $sortieFichiers.Replace('%', '%%')
    if ($cam.crop) {
      # Plusieurs cameras dans le meme ecran (mosaique OSAIO) : "crop": "x,y,largeur,hauteur" -> reencodage de la zone
      $z = ([string]$cam.crop).Split(','); $filtre = "crop=$($z[2]):$($z[3]):$($z[0]):$($z[1])"
      $enc = "-vf $filtre -c:v libx264 -preset veryfast -b:v ${debit}k -g 30 -pix_fmt yuv420p"
      $encRtsp = "$enc -tune zerolatency"
    } else { $enc = '-c copy'; $encRtsp = '-c copy' }
    "@echo off`r`n`"$adb`" -s $serial exec-out screenrecord --output-format=h264 --size $taille --bit-rate ${debit}000 --time-limit 0 - | `"$ff`" -hide_banner -loglevel error -use_wallclock_as_timestamps 1 -f h264 -i - $enc -f segment -segment_format matroska -segment_time $SegmentSecondes -reset_timestamps 1 -strftime 1 `"$sortie`" $encRtsp -f rtsp -rtsp_transport tcp $rtspLocal" | Set-Content $lot -Encoding ascii
    $p = Start-Process cmd -ArgumentList '/c', $lot -WindowStyle Hidden -PassThru
  }
  elseif ($cam.type -eq 'rtsp') {
    # Flux reseau : rtsp(s):// (copie sans reencodage) ou http(s):// MJPEG (reencode en H.264)
    try { $url = Get-UrlRtsp $cam } catch { Log "Erreur : $($_.Exception.Message)"; Start-Sleep 60; continue }
    if ($url -match '^https?://') {
      $enc = Encodage $debit
      $a = "-hide_banner -loglevel error -reconnect 1 -reconnect_streamed 1 -reconnect_delay_max 5 -use_wallclock_as_timestamps 1 -i `"$url`" " +
           "-map 0:v:0 -an $enc -f segment -segment_format matroska -segment_time $SegmentSecondes -reset_timestamps 1 -strftime 1 `"$sortieFichiers`" " +
           "-map 0:v:0 -an $enc -f rtsp -rtsp_transport tcp $rtspLocal"
    } else {
      $a = "-hide_banner -loglevel error -rtsp_transport tcp -timeout 15000000 -i `"$url`" " +
           "-map 0:v:0 -map 0:a:0? -c copy -f segment -segment_format matroska -segment_time $SegmentSecondes -reset_timestamps 1 -strftime 1 `"$sortieFichiers`" " +
           "-map 0:v:0 -c copy -f rtsp -rtsp_transport tcp $rtspLocal"
    }
    $p = Start-Process $ff -ArgumentList $a -WindowStyle Hidden -PassThru
  }
  elseif ($cam.type -eq 'usb') {
    # Camera USB / carte de capture branchee sur CE PC (DirectShow) : H.264 (+ son AAC dans le fichier si "audio" est indique)
    if (-not (Nom-Valide $cam.device) -or ($cam.audio -and -not (Nom-Valide $cam.audio))) { Log 'Nom de peripherique invalide'; Start-Sleep 60; continue }
    $enc = Encodage $debit
    $entree = '-f dshow -rtbufsize 256M'
    if ($cam.taille) { $entree += " -video_size $($cam.taille)" }
    if ($cam.fps) { $entree += " -framerate $($cam.fps)" }
    $dev = "video=$($cam.device)"
    $sonF = ''
    if ($cam.audio) { $dev += ":audio=$($cam.audio)"; $sonF = '-map 0:a -c:a aac -b:a 96k' }
    $a = "-hide_banner -loglevel error $entree -i `"$dev`" " +
         "-map 0:v $enc $sonF -f segment -segment_format matroska -segment_time $SegmentSecondes -reset_timestamps 1 -strftime 1 `"$sortieFichiers`" " +
         "-map 0:v $enc -f rtsp -rtsp_transport tcp $rtspLocal"
    $p = Start-Process $ff -ArgumentList $a -WindowStyle Hidden -PassThru
  }  else { Log "Type inconnu : $($cam.type)"; Start-Sleep 60; continue }

  if (-not $echecs) { Log 'Enregistrement actif' }
  $debut = Get-Date; $progres = $debut; $vuAvant = ''; $n = 0; $echecs = if ($null -eq $echecs) { 0 } else { $echecs }
  while (-not $p.HasExited) {
    Start-Sleep 20
    if (++$n % 3 -eq 0) {
      Purger
      $cc = Config-Courante
      if (-not $cc.Cam -or -not $cc.Cam.actif) { Arreter-Arbre $p; break }
    }
    # Chien de garde : flux bloque (le processus tourne mais plus rien n'est ecrit).
    # La taille est lue en OUVRANT le fichier : la liste du dossier garde une taille/date perimee tant que FFmpeg ecrit
    # (ce qui faisait redemarrer a tort un enregistrement qui fonctionnait).
    $vu = Etat-Enregistrement
    if ($vu -ne $vuAvant) { $vuAvant = $vu; $progres = Get-Date }
    elseif (((Get-Date) - $progres).TotalSeconds -gt 120) { Log 'Aucune donnee depuis 2 min : redemarrage'; Arreter-Arbre $p; break }
  }
  if (((Get-Date) - $debut).TotalSeconds -lt 20) { $echecs++ } else { $echecs = 0 }
  if ($echecs -le 1 -or $echecs % 30 -eq 0) { Log "Enregistrement interrompu (camera debranchee, eteinte ou injoignable ?), nouvelle tentative" }
  if ($cam.type -eq 'rtsp' -and $cam.mac -and $echecs -ge 3 -and $echecs % 3 -eq 0) { Retrouver-Camera }
  Start-Sleep ([Math]::Min(60, 10 * [Math]::Max(1, $echecs)))
}
