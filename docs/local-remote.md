# Local Remote

Open **Local Remote** with **F7** in the main menu or Network options. It is off
by default and runs while USCE is open. Choose **Invite players** for the phone
browser QR or **Pair owner** for the separate Flutter pairing QR. A player can
request and vote for songs but cannot start playback. The owner approves and
orders requests, starts songs, and can use the D-pad inside USCE. Use **F9** to
revoke the paired owner from the game.

The owner remote's **Random song** button opens the song selector and highlights
a random song without starting a round. In **Settings → Guest permissions**, match
the guest number shown in their browser and grant **Game controller**, **Play
installed songs**, **Preview installed songs**, or **Suggest a random song** independently. Permissions are
off by default and can be revoked during the room. Guest controllers cannot
open settings or confirm host dialogs, and only guests with playback permission
can start an installed song from the song selector. No permission authorizes
downloads, installation, or account access.

Tap a song to open its details in either app. For an installed song, **Play song**
starts it using the configured players, replacing a song already in progress.
**Random song** also stops an in-progress song before showing the new selection.
**Show in song selector** opens the song selector, highlights the song, and
plays the configured preview without starting a round. The owner can use either
action from other game screens. USCE can stop the current song or leave Party
mode to do this. If the chart editor has unsaved changes, confirm that you want
to discard them on the PC. If the song is outside the current category or filter,
USCE switches to its folder. Guests need **Preview installed songs** permission
to use the preview action, and **Play installed songs** to play directly.

The player room and the owner app share the same three screens: **Songs** to
find a song, **Requests** for songs waiting for approval, and **Queue** for what
plays next. Players land on **Songs**. The owner lands on **Queue**, where the
main button starts the next song. The top-bar **Game controller** opens the D-pad
and playback keys over the current screen, including in the guest room when
the host has enabled guest controls. Close it to return to what you were doing.
The browser's Back button returns players to **Songs**;
Android's Back button returns the owner to **Queue**.

Guests can switch **Songs** from **Installed** to **UltraStar España** when the
game has an active catalog session. **Request** sends the song to
**Download requests** in the owner's **Requests** screen. The owner can approve
or dismiss it. These requests do not start downloads or join the playback
queue. Only the owner app can manage the catalog account.

From the paired owner app, tap the QR button in **Requests** or **Queue**, or
**Settings → Invite players**, to show the player QR on USCE's main menu or
Network options screen. Close any open dialog first.

The room uses TCP 8765 and the owner uses TLS on TCP 8766. Discovery uses UDP
5353; the printed or QR address also works without discovery. On a machine
with several network interfaces, `--local-remote <IPv4 address>` overrides
the automatically selected listen address for the run. No hosted relay or
internet connection is needed for pairing, requests, or playback control.

The room and vote sessions reset when the game closes. USCE stores the owner
certificate and token digest in its per-user app configuration directory. The
owner client pins the certificate from the QR and stores the token in the
phone's secure storage. Discovery never supplies the trusted fingerprint.

## Song management

On Windows with Microsoft Edge WebView2 Runtime or on macOS 14 or newer, a
paired owner can manage the computer's UltraStar España session from
**Settings → UltraStar España account**. The owner connection sends the
password over pinned TLS. USCE passes it through a private pipe to the account
helper (WebView2 on Windows, WebKit on macOS) and doesn't save it on the computer.
The owner app remembers the last submitted credentials for the paired
computer in iOS Keychain or encrypted Android storage. Use **Forget saved
credentials** to remove them from the phone.
USCE selects the site's **Remember me** option when available so the browser
session can survive a restart.
On Windows, the helper starts by searching Google for **UltraStar España** and
opening the official result. If Google shows a consent prompt, answer it in the
verification window. The helper waits for the landing page to clear browser
verification before opening the forum login page, even for a status check or
search. On macOS, the helper starts at the forum login page. Both only open
**Canciones** after confirming a signed-in session. If the site requires browser
verification on Windows, complete it in the UltraStar España window on the computer. The
window can follow redirects and open pop-ups on other domains. If the check
times out on Windows, the verification window stays open so the owner
can finish the check and retry from the app. In **Songs → UltraStar España**, choose
**Title**, **Artist**, or **All fields** (title, artist, and comment) and page
through the results. An install sends only a
catalog result ID to USCE. The helper retrieves the torrent in its signed-in
session and queues it in the existing song installer. The phone can still
import a local `.torrent` file separately.
Catalog downloads retain their artwork in **Downloads**, which opens from
**Songs** or **Settings**. You can keep adding songs while an install runs.
USCE downloads up to five song torrents at once and installs completed
downloads one at a time. Active and waiting jobs can be cancelled in
**Downloads**. The queue lives in the current USCE session and is cleared
when USCE closes. **Songs →
Installed** shows available local covers and opens the song's details when
tapped.

Install from UltraStar España or import a `.torrent` from **Downloads** in the
owner app. The
helper is launched on demand and uses the `-songpath` directory if one was
configured; otherwise it uses the game's user songs directory. When the game
is on a screen where it cannot refresh the installed catalog, the job shows
that the files are ready and the game is still waiting to refresh.
Public torrents keep their original trackers and can also announce to the
bundled [ngosang/trackerslist](https://github.com/ngosang/trackerslist) selection.
Private torrents keep only their original trackers.

To move an installed song to recoverable trash, open it under **Songs → Installed**
in the owner app and choose **Move to trash**. USCE moves to a screen where it
can release the song's media before moving its files. Restore a
trashed song by moving its files back to their original relative paths. Shared
media, scores, and unrelated files are left alone. If references cannot be
verified, the helper keeps the media where it is.

For local builds, use Python 3.13 (or 3.11 on Linux):

```sh
python -m pip install -r tools/local-remote/requirements.txt
python tools/local-remote/install-wheel.py
python tools/local-remote/build-helper.py --output game --notices-dir game/runtime
```

For a Windows build with account support, also run
`powershell -ExecutionPolicy Bypass -File tools/local-remote/build-catalog-account-windows.ps1`.

The macOS helper built with the current upstream wheel requires macOS 15 or
later. This does not change the minimum OS for the USCE game or playback remote.
If the helper is not present, the browser room and the owner controls still work.

See [the karaoke-box profile](../dists/karaoke-box/README.md) for fullscreen
startup and the optional Linux service.

## Windows package smoke test

In a signed-in Windows test session, install a fresh package or extract the
portable package, and make sure another USCE instance is closed. A headless
VM with a signed-in guest session also works. With Python and Flutter
available, run the following from the source checkout. The test copies the installation into
a temporary directory, uses a generated lyrics-only chart, and drives only the
test game's window. It reads the invitations USCE writes to the clipboard.
On Windows it uses `--karaoke-box` to show the first invitation once the GUI
main menu is ready, without relying on console output from the packaged game.

```powershell
Push-Location mobile
flutter pub get
Pop-Location
python tools/test_local_remote_game.py --game 'C:\path\to\usce.exe' --dart 'C:\flutter\bin\cache\dart-sdk\bin\dart.exe'
```

The expected final screen is `song_select`, after `player_setup` and `singing`.
Pass neither a DLL override nor a development DLL path: the test is meant to
exercise the package as shipped. It requires an interactive Windows desktop
for the SDL window and local pairing confirmation.

## Physical-phone acceptance

For a physical iPhone that will open the app from its Home Screen, install a
signed profile or release build. A Flutter debug build requires a debugger.
Use `usce -window` when starting a desktop build for a hands-on test.

1. Put the computer and phone on the same Wi-Fi or LAN, enable Local Remote,
   and allow incoming connections if the desktop firewall prompts for USCE.
2. Unlock the iPhone. In the owner app, tap **Scan owner code**, allow Camera
   access, and scan the QR from **F8** in USCE. Allow Local Network access if
   iOS asks, then confirm pairing in USCE. Check that the owner's **Queue**
   opens and that an owner control changes the game screen.
3. In **F7 → Invite players**, display the player QR. Scan it with the phone's
   camera and open the link in Safari. Find a song and request it; verify it
   appears in the owner's **Requests**. The same iPhone can switch between the owner
   app and Safari; a second phone can test simultaneous use.
4. Approve and start the request, assign a real microphone in player setup,
   and sing through results. Check that a score is recorded and that the
   owner can return to song selection.
