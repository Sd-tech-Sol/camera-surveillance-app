# Place la fenetre de l'emulateur : paysage, ~1/3 de la largeur d'un ecran horizontal, coin haut-droit, toujours au premier plan.
param([double]$Fraction = 0.34, [switch]$SansPremierPlan, [string]$Ecran = 'droite')
Start-Transcript -Path "$PSScriptRoot\..\placer.log" -Force | Out-Null
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System; using System.Runtime.InteropServices;
public class WinPos {
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
}
"@
$p = $null
for ($i = 0; $i -lt 60 -and -not $p; $i++) { $p = Get-Process 'qemu-system-x86_64' -ErrorAction SilentlyContinue | ? { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -match 'Android Emulator' } | Select -First 1; if (-not $p) { Start-Sleep 1 } }
if (-not $p) { exit 1 }
$h = $p.MainWindowHandle
$screens = [Windows.Forms.Screen]::AllScreens | ? { $_.Bounds.Width -gt $_.Bounds.Height } | Sort-Object { $_.Bounds.X }
$s = if ($Ecran -eq 'gauche') { $screens[0] } elseif ($Ecran -eq 'centre') { $screens | ? Primary | Select -First 1 } else { $screens[-1] }
$wa = $s.WorkingArea
$w = [int]($wa.Width * $Fraction); $hgt = [int](($w - 60) * 9 / 16) + 40   # barre d'outils laterale + barre de titre
$x = $wa.Right - $w - 8; $y = $wa.Top + 8
Start-Sleep 3
$after = if ($SansPremierPlan) { [IntPtr](-2) } else { [IntPtr](-1) }   # NOTOPMOST / TOPMOST
# L'emulateur recree/repositionne sa fenetre pendant le demarrage : on reapplique plusieurs fois.
foreach ($i in 1..5) {
  $p = Get-Process 'qemu-system-x86_64' -ErrorAction SilentlyContinue | ? { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -match 'Android Emulator' } | Select -First 1
  if ($p) { [void][WinPos]::SetWindowPos($p.MainWindowHandle, $after, $x, $y, $w, $hgt, 0x0050) }
  Start-Sleep 4
}

