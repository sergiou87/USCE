# USCE Local Remote: implementation plan

Build Local Remote on `sergio-additions` as an opt-in feature of the desktop game.
USCE runs the local server while the game is open. Players join from a browser
without installing anything; the owner uses Flutter to control the game and
manage the library. A future karaoke-box setup runs the same game, server, and
clients with appliance-specific startup and Wi-Fi settings.

## 1. Build the local server and access model

- Run the HTTP server on a background thread. It serves the player web app and
  a versioned API shared with Flutter. The game thread publishes read-only
  snapshots and applies commands from a bounded queue. Network requests,
  downloads, and file operations stay off the game thread.
- Reuse the command semantics and game-side handlers from the
  [native remote API](../docs/usce-game-bridge-ipc.md), including acknowledgments,
  catalog identities, and screen restrictions. Keep the existing hosted
  companion working independently.
- Add a **Local Remote** setting, off by default. When enabled, show the actual
  address and whether the server is listening. Handle a busy port, firewall
  restrictions, and network changes without interrupting gameplay.
- Give players a **room QR and URL**. Give the owner a **separate Flutter pairing
  flow** with a short-lived challenge and explicit confirmation in USCE. Keep
  owner pairing across restarts and make paired devices revocable from the game.
  Enforce permissions on every request: a player session cannot call owner
  operations by making a direct API request. Settle LAN transport and session
  protection before enabling owner controls outside development.

**First milestone:** on Windows and macOS, open USCE normally, scan the room QR,
request a song from the browser, and approve and start it from Flutter. It works
without internet access, and a player cannot start the song or navigate the TV.

## 2. Build the player web app

- Make the room usable in an ordinary phone browser. Players can search the
  installed library, request a song, vote on pending requests, and see what's
  playing and what's next.
- Keep requests separate from the approved playback queue. A vote can move a
  request up the requests list. The owner decides what gets queued and when it
  starts. Leave automatic advancement for a later, explicit owner setting.
- Start with one vote per player session per request, no duplicate pending
  requests for the same song, and reasonable request limits. Use stable song
  identities so a library refresh can't turn a pending request into a different
  song. Keep the room and its requests session-scoped for the first release.

**Done when:** several phones can join, request and vote while a song is playing,
without changing the game screen or interrupting playback.

## 3. Build the Flutter owner remote

- Bring the existing Flutter client from `ultrastar-songs-finder/mobile/` into the
  repo with its source and assets, preserving attribution and checking
  redistribution permissions. Reuse its discovery and manual address entry,
  along with the UltraStar España catalog and `.torrent` import flows. Adapt its
  `lib/server.dart` client to USCE's API.
- Give the owner a request inbox and controls to approve, dismiss, and reorder
  songs. Add direct playback actions such as **Start next**, **Pause**, **Resume**,
  and **Skip** where the current game state permits them.
- Add a D-pad with **Up, Down, Left, Right, OK, and Back** for general navigation.
  Route those actions through USCE's own input handling. They should work
  independently of which desktop app has focus, without moving the OS cursor or
  injecting OS keystrokes. Add an in-game touchpad only if playtesting identifies
  a screen that needs it.
- Expose a small set of settings that are useful during a session. Use the
  existing apply and save paths so a remote change doesn't commit unrelated
  edits someone has open on the TV.

**Done when:** the owner can get from the main menu through song selection,
player setup, singing, and results using Flutter. Local and remote actions
respect the same modal, transition, and lockdown rules.

## 4. Add owner-only song installation and deletion

- **Install:** Extract the reusable libtorrent work from
  `ultrastar-songs-finder/downloads.py` into a command-line helper. USCE launches
  it only for a download job and reads progress off the game thread. Start with
  one active job. Validate the package, stage it outside the scanner's view, and
  publish without overwriting files. Use USCE's configured song directories and
  [existing library refresh](../src/base/USongs.pas). Show when files are installed
  but the refreshed catalog isn't ready yet.
- **Delete:** Identify songs by catalog ID and revision, reject stale requests
  and songs in use, and move the chart and unshared media to recoverable trash.
  Preserve scores, shared media, and unrelated files. Refresh the catalog and
  mark any affected room requests unavailable.
- **Package:** Ship the helper and its dependencies for Windows, macOS, and
  Linux. Users shouldn't need to install Python or libtorrent themselves. If the
  helper is missing or fails to launch, report that installation is unavailable
  while leaving the rest of Local Remote usable.

**Done when:** the owner can install a song from Flutter and players can request
it without a game restart. Cancelling a download or killing the helper leaves no
partial song visible. Deleting a song removes it from the live catalog without
losing scores or shared media.

## 5. Validate desktop releases, then add the appliance profile

Test the packaged feature on Windows, macOS, and Linux with real phones. Cover
firewall prompts, reconnects, simultaneous clients, pairing revocation, and game
shutdown. Check playback and input responsiveness while clients browse and a
download runs. Verify that upgrades preserve existing libraries, settings, and
scores.

Later, the **karaoke-box installer** adds fullscreen auto-start, crash restart,
and the Local Remote defaults. If the box is already on Ethernet or Wi-Fi, the
desktop room and owner pairing flows work as-is. If it needs first-boot Wi-Fi
setup, add an optional OS-specific backend: USCE draws the setup QR codes on its
own screen, a phone browser completes setup, and a failed join restores the
temporary hotspot. That work should require no changes to the player room or
Flutter API.

## Commit sequence

Work directly on `sergio-additions` in focused commits with descriptive messages.
No pull requests are planned for this branch. Use these milestones to organize
the commits:

1. Prove the paired end-to-end flow from browser request to Flutter approval and start.
2. Add the player room and voting.
3. Add owner navigation and settings.
4. Add song management and package the download helper.
5. Add the appliance profile when desktop support is ready.

## Implementation and verification

- Implemented: desktop Local Remote, separate player and owner pairing QR codes,
  the browser request/voting room, Flutter owner controls and music volume,
  discoverable owner reconnect, torrent jobs, recoverable trash, desktop helper
  packaging hooks, and the fullscreen `--karaoke-box` profile.
- Verified: the Apple Silicon standalone macOS bundle serves the browser UI,
  accepts a request for a scanned song, and completes the lyrics-only playback
  flow using the real Flutter API adapter. The smoke test observes player setup,
  singing, and return to song selection. Local pairing is confirmed through
  the game's SDL input path. The separate loopback fixtures exercise the
  actual Dart API adapter, certificate pinning, owner confirmation, playback
  command delivery, cancel, trash, and catalog refresh. Native transport and
  Pascal API tests also run in an ARM64 Ubuntu container. A generated torrent
  transferred from a loopback peer on macOS, and the standalone Apple Silicon
  helper ran its packaged libtorrent self-check. The iOS simulator app and
  Android debug APK both build.
- Verified: on Windows 11 ARM64 with x64 emulation, the smoke test observed
  `player_setup`, `singing`, and return to `song_select` for a browser-requested
  song approved and started through the Flutter API adapter. The run used the
  current Win64 game and Local Remote DLL in a copy of the 2026.12.1 portable
  package; the existing release supplied the media DLLs and assets. All three
  Windows native tests passed, including bounded HTTP shutdown. A subsequent
  fresh NSIS installer built from the branch was installed into an empty
  destination in the headless Windows VM. The installed executable's SHA-256
  matched the freshly built executable. The same lyrics-only smoke test passed
  from the installed files (`player_setup`, `singing`, `song_select`). The
  installer used the 2026.12.1 media DLLs and themes; the optional song helper
  was excluded because the VM could not download its build dependencies.
  On a subsequent attempt the dependencies were verified against their
  published SHA-256 digests and a fresh installer deployed the helper and its
  notices. In the Windows 11 ARM64 VM, the x64 libtorrent 2.1.3 wheel could be
  imported, but creating its session raised an access violation (also observed
  with 2.1.1). The installed helper exited with `0xC0000005` after receiving a
  valid generated torrent. The same test torrent downloaded from the local
  test peer on macOS.
- On native x64 Windows 11 Pro (build 26200, AMD Ryzen 5 6600H), the pinned
  libtorrent 2.1.3 wheel under x64 Python 3.13 opened a listening session on
  loopback. The freshly built standalone helper passed its runtime check and
  installed the generated song from a loopback peer. The chart and audio
  matched the seed byte-for-byte. All seven song-helper tests, all three
  native transport tests, and the Pascal Local Remote API fixture passed.
  The session startup failure seen in the ARM64 VM did not reproduce here.
  The first installed-game smoke run reached `refreshing` and timed out on a
  populated main menu. The library refresh previously published only from
  song selection or an empty main menu. A pending Local Remote song job can
  now publish from a stable main menu even when the library already has songs.
  After rebuilding, a fresh NSIS test install ran on a private Windows desktop
  with elevation, registry writes, and shortcuts disabled in the test installer.
  It used the 2026.12.1 media DLLs and themes; the game, native transport, and
  helper were freshly built. The installed binaries and helper notices matched
  the staged files by SHA-256. The Dart owner adapter installed the fixture
  torrent, and the guest API found and accepted a request for the new song while
  USCE remained at the main menu. The packaged playback smoke test also passed.
  The standard installer built successfully; its system integration was not
  exercised on this machine.
- Physical validation remains: scan the codes from real phones and sing through
  a complete session using the shipped Windows, macOS, and Linux packages;
  verify firewall and local-network prompts, playback during a download, and
  direct-display startup on the appliance hardware. The current packaged
  torrent helper requires macOS 15 or later; the game and remote playback controls
  keep their existing macOS requirements.
- Physical iPhone: the separately signed **USCE Owner Test** release build
  scanned the owner QR from the windowed macOS game. The tester confirmed
  pairing and USCE persisted the owner session. The test exposed a usability
  issue with the small game controls, which now have a dedicated remote screen.
  On the iOS simulator, Safari opened the decoded player invitation and
  successfully requested `USCE Phone Test`. A second run with USCE inside a
  private Linux Xvfb display verified URL pairing in the Flutter app, approval
  of the Safari request, and that the guest API marked the same request as
  approved. The redesigned remote displayed `Right · Accepted` on the main
  menu and `Pause · Unavailable on this screen`. This does not test physical
  haptics. A subsequent isolated run used a fresh database with zero scores.
  Simulator Safari requested `USCE Capture Acceptance`; the Flutter owner
  app approved it, started it, and confirmed player setup. SDL's disk
  capture device fed a generated 440 Hz tone at 44.1 kHz. After playback
  finished, the database contained one matching score: `Player1`, `10000`.
  This verifies the capture-to-score path with deterministic input, not a
  physical microphone. Physical Safari acceptance remains open. Run
  automated UI checks in an isolated graphical session without activating
  windows on the user's Mac desktop.
- As requested for the desktop-first scope, first-boot Wi-Fi provisioning is
  deferred. The appliance profile works on a network already configured by the
  operating system.

### UltraStar España desktop catalog probe

On Apple Silicon macOS, a windowless WKWebView received a Cloudflare
verification page (HTTP 403), followed by the normal catalog (HTTP 200) without
input. The existing Flutter parser returned 30 title/artist pairs and reported
that the browser was signed out. The same probe also reached the forum login
form (HTTP 200). In the visible probe, the owner signed in directly on the
site. Opening the catalog again in the same WKWebView returned HTTP 200,
`signedIn: true`, and 30 title/artist pairs. These observations don't establish
that future verification will be automatic, that login survives a helper
restart, or that authenticated downloads work.

On the iPhone 18 Pro simulator, submitting through the Flutter owner account
page signed in to the live site on the Mac. The helper reported 30 title/artist
pairs from the signed-in catalog, and the Flutter accessibility tree exposed
both the signed-in state and a live result (Aitana, “Conexión psíquica”). The
owner-only endpoint also passed the loopback API fixture, including clearing
the snapshot on sign-out. This does not exercise torrent downloads.

From the repository root, run `swift tools/local-remote/catalog_probe.swift`
on macOS 14 or newer. Use `--interactive --login` to sign in on the Mac in the
probe's dedicated browser profile, then choose **Catalog** to check the signed-in state.
The probe emits catalog metadata and a sign-in boolean on stdout. It doesn't
export session cookies, protected links or artwork. The client integration
still needs a separate public metadata snapshot for the guest and owner views;
authenticated downloads remain an owner-only operation on the server.
