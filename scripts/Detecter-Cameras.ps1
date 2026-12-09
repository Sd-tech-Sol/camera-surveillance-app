# Detecte les cameras : USB / capture video branchees sur CE PC (DirectShow) et, avec -Reseau, les cameras IP du reseau local
# (ONVIF WS-Discovery + recherche des ports RTSP 554 / 8554 sur le sous-reseau). Lecture seule : rien n'est modifie.
# -Json : sortie JSON (utilisee par le tableau de bord).
param([switch]$Reseau, [switch]$Json)
. "$PSScriptRoot\Commun.ps1"
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ff = Get-Ffmpeg

# ---- USB / DirectShow
$usb = @(); $audio = @()
$lignes = & $ff -hide_banner -list_devices true -f dshow -i dummy 2>&1 | ForEach-Object { $_.ToString() }
foreach ($l in $lignes) {
  if ($l -match '"([^"]+)"\s+\((video|audio)\)') {
    if ($Matches[2] -eq 'video') { $usb += $Matches[1] } else { $audio += $Matches[1] }
  }
}
$etat = @{}
try { Get-PnpDevice -Class Camera, Image -ErrorAction SilentlyContinue | ForEach-Object { $etat[$_.FriendlyName] = [string]$_.Status } } catch {}
$usbListe = @($usb | Select-Object -Unique | ForEach-Object {
  $n = $_
  $mic = $audio | Where-Object { $_ -match [regex]::Escape(($n -replace '\s*\(.*$', '')) } | Select-Object -First 1
  [pscustomobject]@{ nom = $n; micro = $mic; statut = $(if ($etat.ContainsKey($n)) { $etat[$n] } else { 'OK' }) }
})

# ---- Reseau
$ip = @()
if ($Reseau) {
  $cfg = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
  $moi = if ($cfg) { $cfg.IPv4Address.IPAddress } else { $null }
  $trouve = @{}
  if ($moi) {
    # 1) ONVIF WS-Discovery (multicast 239.255.255.250:3702)
    try {
      $u = New-Object Net.Sockets.UdpClient((New-Object Net.IPEndPoint([Net.IPAddress]::Parse($moi), 0)))
      $u.Client.ReceiveTimeout = 800
      $sonde = '<?xml version="1.0" encoding="UTF-8"?><e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope" xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing" xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery" xmlns:dn="http://www.onvif.org/ver10/network/wsdl"><e:Header><w:MessageID>uuid:' + [guid]::NewGuid() + '</w:MessageID><w:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To><w:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action></e:Header><e:Body><d:Probe><d:Types>dn:NetworkVideoTransmitter</d:Types></d:Probe></e:Body></e:Envelope>'
      $b = [Text.Encoding]::UTF8.GetBytes($sonde)
      [void]$u.Send($b, $b.Length, '239.255.255.250', 3702)
      $fin = (Get-Date).AddSeconds(3)
      while ((Get-Date) -lt $fin) {
        try {
          $ep = New-Object Net.IPEndPoint([Net.IPAddress]::Any, 0)
          $r = [Text.Encoding]::UTF8.GetString($u.Receive([ref]$ep))
          $nom = ''
          if ($r -match 'onvif://www\.onvif\.org/(?:name|hardware)/([^\s<]+)') { $nom = [Uri]::UnescapeDataString($Matches[1]) }
          $a = $ep.Address.ToString()
          if (-not $trouve.ContainsKey($a)) { $trouve[$a] = @{ ip = $a; onvif = $true; ports = @(); info = $nom } } else { $trouve[$a].onvif = $true; if ($nom) { $trouve[$a].info = $nom } }
        } catch { }
      }
      $u.Close()
    } catch { }
    # 2) Ports RTSP courants sur le sous-reseau /24 de ce PC
    $base = ($moi -replace '\.\d+$', '.')
    $taches = @()
    foreach ($i in 1..254) {
      $h = "$base$i"; if ($h -eq $moi) { continue }
      foreach ($p in 554, 8554) { $c = New-Object Net.Sockets.TcpClient; $taches += [pscustomobject]@{ ip = $h; port = $p; c = $c; t = $c.ConnectAsync($h, $p) } }
    }
    try { [void][Threading.Tasks.Task]::WaitAll(@($taches | ForEach-Object { $_.t }), 1500) } catch { }
    foreach ($x in $taches) {
      if ($x.t.Status -eq 'RanToCompletion' -and $x.c.Connected) {
        if (-not $trouve.ContainsKey($x.ip)) { $trouve[$x.ip] = @{ ip = $x.ip; onvif = $false; ports = @(); info = '' } }
        $trouve[$x.ip].ports += $x.port
      }
      $x.c.Close()
    }
  }
  $ip = @($trouve.Values | Sort-Object { [version]$_.ip } | ForEach-Object { [pscustomobject]@{ ip = $_.ip; onvif = $_.onvif; ports = @($_.ports); info = $_.info } })
}

$res = [pscustomobject]@{ usb = $usbListe; micros = @($audio | Select-Object -Unique); reseau = $ip; reseau_cherche = [bool]$Reseau }
if ($Json) { $res | ConvertTo-Json -Depth 5 -Compress; return }
"Cameras USB / capture sur ce PC :"
if ($usbListe) { $usbListe | ForEach-Object { "  - $($_.nom)  (micro : $(if ($_.micro) { $_.micro } else { 'aucun' }) ; etat : $($_.statut))" } } else { '  (aucune)' }
if ($Reseau) {
  "Cameras / flux sur le reseau local :"
  if ($ip) { $ip | ForEach-Object { "  - $($_.ip)  ports RTSP : $($_.ports -join ',')  $(if ($_.onvif) { '[ONVIF] ' })$($_.info)" } } else { '  (aucune trouvee ; elle doit etre allumee, sur le meme reseau, avec RTSP/ONVIF active)' }
}
