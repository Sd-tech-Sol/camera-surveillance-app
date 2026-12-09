# Desactive une camera : son enregistrement s'arrete (en moins d'une minute) et elle disparait du tableau de bord.
# Les enregistrements deja faits sont CONSERVES (<dossier_enregistrements>\<id>) : pour liberer la place, les supprimer a la main.
# -Reactiver : remet la camera en service.
param([Parameter(Mandatory)][string]$Id, [switch]$Reactiver)
. "$PSScriptRoot\Commun.ps1"
$cfg = Lire-Cameras
$cam = $cfg.cameras | Where-Object { $_.id -eq $Id }
if (-not $cam) { throw "Camera inconnue : $Id" }
$cam.actif = [bool]$Reactiver
Ecrire-Cameras $cfg
if ($Reactiver) { & "$PSScriptRoot\Gerer-Cameras.ps1"; "Camera $Id reactivee." }
else { "Camera $Id desactivee ; ses enregistrements sont gardes dans $($cfg.dossier_enregistrements)\$Id." }
