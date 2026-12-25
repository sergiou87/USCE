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
connection and stores the pairing in the phone's secure storage. The legacy
Songs Finder connection remains accessible from the app menu while the new
song management endpoints are being developed. See the
[Local Remote plan](../plan/local-remote.md) for the remaining work.
