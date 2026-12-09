# Security

## Reporting a vulnerability
Please report security problems **privately** through GitHub's "Report a vulnerability" (Security tab of this repository) rather than a public issue. Include the Windows version, the steps to reproduce and the impact. Do not include real camera addresses, passwords or recordings.

## Design choices
- The dashboard and the video server listen on `127.0.0.1` only; the dashboard checks the `Host` header and requires a custom header on every state-changing request.
- Camera passwords are encrypted with Windows DPAPI (current user) in `secrets\`, never written in clear text, never put in stream URLs stored on disk, and never passed on a command line.
- The network scanner only targets private address ranges, never guesses passwords and makes a single authentication attempt per camera.
- Downloads (Android emulator, platform-tools, system image, MediaMTX) come from official sources and are checksum-verified before use.
- The software does not change firewall rules by itself: the optional kit for sharing a USB camera prints the rule and only creates it with an explicit flag and confirmation.

## Out of scope / known limits
- RTSP on the local network is not encrypted; never expose it to the Internet.
- Anyone with access to your Windows account can read your recordings and decrypt the stored camera passwords.
