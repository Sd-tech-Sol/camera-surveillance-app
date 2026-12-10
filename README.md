# Camera Surveillance

*Read this in [French / en français](README.fr.md).*

**Loop recording and a local dashboard for your own cameras, on Windows 10/11, using free and official tools.**

## What it does
- **Loop recording** per camera: 10-minute files, configurable retention (oldest files are deleted first, a free-disk reserve is respected).
- **Local dashboard** (`http://127.0.0.1:8765`, this computer only): live view, rewind on a timeline, motion markers, zoom, clip export, camera mosaic, per-camera storage breakdown.
- **Camera types**
  - **RTSP / ONVIF** (Hikvision, Dahua, Reolink, Tapo, Axis, Foscam…): FFmpeg copies the stream without re-encoding (very light).
  - **USB** (on this PC, or on another PC of your network with the `kit-autre-pc` kit): NVIDIA hardware encoding when available.
  - **"App-only" cameras** (no RTSP stream, e.g. some Wi-Fi cameras that only work with the OSAIO app): the app runs in Google's official Android Emulator, headless, and its screen is recorded.
  - HTTP/MJPEG streams (phone, Raspberry Pi…).
- **Network discovery** (`scripts\Chercher-Cameras.cmd`, or ➕ Camera in the dashboard): finds RTSP/ONVIF cameras on your private networks; **you choose** which ones to add.
- **Background operation**: everything starts without a window; optional autostart at logon.

## Install
Requirements: 64-bit Windows 10/11, Windows PowerShell 5.1 (built in), Python 3.9+, FFmpeg. For app-only cameras: hardware virtualization enabled (BIOS + the Windows *Windows Hypervisor Platform* feature), about 12 GB free during installation, about 7 GB afterwards.

```powershell
git clone https://github.com/Sd-tech-Sol/camera-surveillance-app CameraSurveillance
cd CameraSurveillance
.\Installer.ps1 -Verifier                  # downloads nothing: checks prerequisites and download addresses
.\Installer.ps1 -InstallerDependances      # installs Python and FFmpeg with winget if missing (then reopen PowerShell)
.\Installer.ps1                            # full installation
.\Installer.ps1 -SansAndroid               # RTSP / USB cameras only (~110 MB, no emulator)
```
Options: `-Dossier D:\Cameras` (where recordings and exports go), `-DemarrageAuto` (scheduled task: starts at logon and checks every 5 minutes that everything is still running, restarting only what stopped; your account, no elevated rights). To stop surveillance for good, disable the `Camera-Surveillance-Demarrage` task first.

The installer downloads only from official sources and **verifies checksums**: Android Emulator, platform-tools and the Android 14 Google Play image from `dl.google.com` (SHA-1 from Google's catalog); MediaMTX from the project's official releases (version and SHA-256 pinned in `Installer.ps1`). It does not touch the firewall, Windows Defender or your router, and creates no account.

### First use with an app-only camera
1. `.\scripts\Fenetre-Android.ps1` opens the emulator with a window (first boot: 1–3 minutes).
2. In the emulator: Play Store → install your camera's app, **sign in with your own account**, show the camera full screen.
3. Close the window. Double-click the **Camera Surveillance** desktop shortcut: recording and the dashboard start in the background.

> Automatic opening of the camera inside the app is tuned for OSAIO (`com.afar.osaio`). Another app will be launched, but `Lancer-Camera.ps1` would need adapting for it to open the camera by itself.

### RTSP, USB and network cameras
Dashboard → **➕ Camera**: a checklist per type, copyable commands, USB and network detection. From the command line: `scripts\Ajouter-Camera.ps1` (see the script header). An example configuration is in `cameras.exemple.json`. (The interface and scripts are in French.)

## Security and privacy
- Everything stays **on your computer**: the dashboard and the video server (MediaMTX) listen on `127.0.0.1` only. No telemetry added, no external service.
- **No clear-text passwords**: camera passwords are encrypted with Windows (DPAPI, tied to your Windows account) in `secrets\`. Stream URLs never contain a password. `secrets\`, `cameras.json` and `avd\` (which holds your app sessions) are excluded from git.
- **Network discovery** scans private addresses only (192.168.x.x, 10.x.x.x, 172.16–31.x.x), never the Internet; it never guesses a password; one attempt per camera (to avoid locking it); you tick what gets added.
- The "other PC" kit publishes **unencrypted** RTSP on the local network, protected by a password: never forward that port to the Internet.
- It does not disable the firewall or antivirus, and does not change your router or your cameras. See [SECURITY.md](SECURITY.md).

## Acceptable use
Use this tool **only on cameras you own or whose owner has agreed**, and on networks you are allowed to scan. Recording people (neighbours, tenants, employees, visitors, sound) is regulated by law (privacy, consent, signage): check the rules where you live. The software is provided as is, without warranty (MIT license).

## Test status
Tested on one Windows 11 PC: an app-only camera in the emulator (24/7 recording, dashboard, clip export), a local USB webcam (with sound), RTSP and MJPEG streams from **local test sources**, network discovery with fake cameras (open, password-protected, wrong password), and a full installation into a fresh folder (checksums verified, virtual device created, Android 14 booted). **Not tested**: real IP cameras of various brands, sharing from a real second PC, other Windows versions, non-NVIDIA graphics cards (falls back to CPU). Stream paths per brand are examples to check against your camera's manual. Feedback is welcome.

## Limits
- Only cameras exposing RTSP/ONVIF are detected automatically; others are added by hand.
- The PC must not go to sleep if you want 24/7 recording.
- Each extra Android emulator uses about 3.7 GB of memory and about 6 % CPU.

## Uninstall
Close the dashboard, remove the `Camera-Surveillance-Demarrage` scheduled task if you created it (`Unregister-ScheduledTask`), the desktop shortcut and the folder. Recordings are in the folder chosen at install time (`-Dossier`); delete them by hand if you wish.

## AI assistance
Created by Sébastien Dubé — idea, requirements, priorities and every approval and final decision are his. Development was AI-assisted with Anthropic Claude Code, under his direction and review; no AI tool is an author, owner or maintainer, and using it implies no affiliation with or endorsement by Anthropic. Final responsibility and maintenance rest with Sébastien Dubé.

## Licenses
MIT (see `LICENSE`). Uses MediaMTX (MIT), hls.js (Apache-2.0, `dashboard\vendor`), FFmpeg, and Google's Android emulator and tools, downloaded from their official sources and subject to their own licenses.
