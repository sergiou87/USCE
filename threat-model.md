# USCE threat model

## Operating assumptions

USCE is a desktop karaoke game. The user runs local code with local files and
chooses the songs, media, and themes installed on their computer. This
model treats that installation and its selected content as trusted.

Normal playback uses a local song library. The baseline does not include an
Internet service accepting arbitrary remote requests. Remote exploitation is
therefore not a primary concern for this operating model.

## Song format and local components

Song TXT files use a defined format for metadata, timing, pitches and lyrics.
The parser checks field types and format requirements. Song metadata can also
reference local audio, video, cover and background files. Media libraries handle
playback and image decoding.

Relevant implementation paths:

- [`src/base/USong.pas`](src/base/USong.pas): song headers and lyric parsing.
- [`src/base/UImage.pas`](src/base/UImage.pas): local image loading.
- [`src/media/UMediaCore_FFmpeg.pas`](src/media/UMediaCore_FFmpeg.pas): media opening.

## Review priorities

Focus reviews on correct playback, compatible song handling, clear errors,
reasonable resource use and preserving songs, scores and settings. Invalid or
unsupported files should produce useful diagnostics rather than disrupt normal
use. Describe a concrete failure and its effect, with reproduction where possible.
Strict format requirements guide validation; they are not a claim that parser
implementations cannot contain bugs.

Keep repository and build automation in its own scope, as described in
[`AUTOMATION.md`](AUTOMATION.md). Revisit these operating assumptions if future
features introduce remote input or services.

## Optional native remote connection

Remote connections are disabled by default. When enabled, the Pascal client
connects directly to the configured hosted relay; there is no local Node adapter.
The bundled native transport provides bounded signaling/PCM queues and TLS-verified
WebSocket I/O. Only assigned remote slots (up to 24, or 12 on legacy relays) receive authenticated,
size-limited PCM; local microphones retain their assignments. Stale frames expire
and duplicated direct/server packets share sequence de-duplication.

The game owns pitch/scoring and consumes audio on its game thread. Network
callbacks do not call game objects. Calibration uses separate queues/buffers and
cannot become singing input. The relay can forward PCM in memory as fallback;
this is not end-to-end encryption through the server. A room code is a pairing
boundary, not an identity guarantee. The generic API strips local paths and limits
media to the current catalog; it does not provide arbitrary file access.

Outgoing messages/media work are bounded and handled on the I/O thread. Slow-stage
diagnostics do not record audio samples. See the [native runtime reference](docs/native-phone-audio.md)
and [API contract](docs/usce-game-bridge-ipc.md).

## Optional Local Remote

Local Remote listens only when enabled and on a selected interface. The player
HTTP room assumes a trusted local network. Its short-lived room sessions expose
public catalog metadata and support requests and votes; they cannot authorize
playback, settings, or file changes. The owner API is a separate TLS listener
with an on-screen certificate pin, explicit local pairing approval, and a
revocable bearer. Multicast announcements are address hints, not authority.

Network callbacks do not access game objects. USCE revalidates queued owner
commands against the active screen and current catalog. Song helpers run as
the game user, run up to five transfers in parallel, and receive only configured
filesystem roots and game-resolved chart paths. Installation stages files outside the
catalog and publishes without overwrite. Installation and deletion serialize
through the library refresh. Deletion checks the chart revision
and preserves media when it cannot prove it is unshared. See
[Local Remote](docs/local-remote.md) for setup and recovery.
