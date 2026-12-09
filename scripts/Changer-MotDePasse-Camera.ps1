# Change le mot de passe memorise (chiffre DPAPI) d'une camera RTSP, par exemple apres -NouveauMotDePasse sur l'autre PC.
# L'enregistreur le relit au prochain redemarrage de FFmpeg (au plus 2 minutes) : rien d'autre a faire.
param([Parameter(Mandatory)][string]$Id, [securestring]$MotDePasse)
. "$PSScriptRoot\Commun.ps1"
$cam = (Lire-Cameras).cameras | Where-Object { $_.id -eq $Id }
if (-not $cam -or -not $cam.utilisateur) { throw "Camera '$Id' inconnue ou sans mot de passe." }
if (-not $MotDePasse) { $MotDePasse = Read-Host "Nouveau mot de passe de la camera '$($cam.nom)'" -AsSecureString }
New-Item -ItemType Directory "$script:Racine\secrets" -Force | Out-Null
$MotDePasse | ConvertFrom-SecureString | Set-Content "$script:Racine\secrets\$Id.dpapi" -Encoding ascii
"Mot de passe mis a jour pour $Id."
