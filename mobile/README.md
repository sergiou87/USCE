# USCE owner app

This Flutter client was imported from Sergio Padrino's `ultrastar-songs-finder`
at commit `aa0ef48`. The Android and iOS projects and catalog integration came
from that project. This checkout does not include generated builds or catalog
content.

For a development build, start USCE with `--local-remote <IPv4 address>`.
Press **F7** in the USCE main menu for the player link or **F8** to copy the
owner invitation. Paste that invitation into the owner app, then approve the
pairing prompt in USCE. Use **F9** in USCE to revoke owner access.

The owner app uses the certificate fingerprint in the invitation to verify the
connection and stores the pairing in the phone's secure storage. The legacy
Songs Finder connection remains accessible from the app menu while the new
song management endpoints are being developed. See the
[Local Remote plan](../plan/local-remote.md) for the remaining work.
