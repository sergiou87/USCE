# USCE owner app

This Flutter client was imported from Sergio Padrino's `ultrastar-songs-finder`
at commit `aa0ef48`. The Android and iOS projects and catalog integration came
from that project. This checkout does not include generated builds or catalog
content.

Press **F7** in the USCE main menu or Network options to enable Local Remote
and open its menu. Choose **Invite players** for the browser QR or **Pair owner**
for the owner QR. Scan the owner QR in the app and approve the pairing prompt
in USCE. Use **F9** in USCE to revoke owner access. If the selected network
interface isn't the one you want, restart USCE with `--local-remote <IPv4 address>`.

The owner app uses the certificate fingerprint in the invitation to verify the
connection and stores the pairing in the phone's secure storage. The app opens
on **Queue**, with **Songs**, **Requests** and **Remote** beside it. Use
**Settings → Find this UltraStar again** if its address changes. The legacy
Songs Finder connection is in **Settings** and on the pairing screen.

On USCE, song installs use the packaged download helper. The current
macOS helper uses a libtorrent wheel targeting macOS 15 or later. On older
macOS builds the browser room and owner playback controls remain available.
**Songs → Installed** can move a chart to recoverable trash while USCE is at its
main menu. Recover files by restoring their relative paths from
`.ultrastar-trash` in the song library.

For appliance startup, see the [karaoke box profile](../dists/karaoke-box/README.md).
