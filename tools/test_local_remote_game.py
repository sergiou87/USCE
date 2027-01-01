#!/usr/bin/env python3
"""Smoke-test a built game with its staged native transport and player assets."""

import argparse
from collections import deque
import json
import os
from pathlib import Path
import queue
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlsplit
from urllib.request import ProxyHandler, Request, build_opener
import wave

ROOT = Path(__file__).resolve().parents[1]
LOOPBACK_HTTP = build_opener(ProxyHandler({}))


def wait_for(description, check, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = check()
        if result:
            return result
        time.sleep(.04)
    raise AssertionError(f'Timed out waiting for {description}')


def read_invitation(read, owner):
    value = read()
    pattern = (r'https://127\.0\.0\.1:8766/#pin=[0-9a-f]{64}&code=[0-9A-F]{16}' if owner
               else r'http://127\.0\.0\.1:8765/#room=[0-9A-F]{24}')
    return value if value and re.fullmatch(pattern, value) else None


def listener_ready(process):
    if process.poll() is not None:
        raise RuntimeError(f'USCE exited before starting Local Remote: {process.returncode:#x}')
    try:
        with LOOPBACK_HTTP.open('http://127.0.0.1:8765/', timeout=1) as page:
            return b'UltraStar Player Room' in page.read()
    except (URLError, TimeoutError):
        return False


def configure_local_keys(executable, runtime, environment):
    flags = shlex.split(subprocess.check_output(['pkg-config', '--cflags', '--libs', 'sdl2'], text=True))
    mac = sys.platform == 'darwin'
    if mac and subprocess.run(['pkg-config', '--exists', 'portaudio-2.0']).returncode == 0:
        flags += ['-DUSCE_SMOKE_PORTAUDIO', *shlex.split(subprocess.check_output(
            ['pkg-config', '--cflags', '--libs', 'portaudio-2.0'], text=True))]
    if mac and executable.parent.name == 'MacOS':
        # The packaged executable uses @executable_path dependencies. Link
        # against their exact install names so dyld interposes those copies.
        bundled = [executable.parent / name for name in ('libSDL2-2.0.0.dylib', 'libportaudio.2.dylib')]
        for flag, dependency in zip(('-lSDL2', '-lportaudio'), bundled):
            if flag in flags and dependency.is_file():
                flags[flags.index(flag)] = str(dependency)
    library = runtime / ('test-input.dylib' if mac else 'test-input.so')
    subprocess.run([os.environ.get('CC', 'cc'), *(['-dynamiclib'] if mac else ['-shared', '-fPIC']),
                    str(ROOT / 'tools/tests/local_remote_sdl_input.c'), *flags,
                    *([] if mac else ['-ldl']), '-o', str(library)], check=True)
    commands = runtime / 'local-key.txt'
    invitation = runtime / 'owner-invitation.txt'
    receipt = runtime / 'local-key-receipt.txt'
    environment['USCE_SMOKE_INPUT'] = str(commands)
    environment['USCE_SMOKE_INPUT_ACK'] = str(receipt)
    environment['USCE_SMOKE_INVITATION'] = str(invitation)
    environment['DYLD_INSERT_LIBRARIES' if mac else 'LD_PRELOAD'] = str(library)
    sequence = 0

    def press(key):
        nonlocal sequence
        sequence += 1
        pending = commands.with_suffix('.pending')
        pending.write_text(f'{sequence} {key}\n', encoding='ascii')
        pending.replace(commands)
        wait_for(f'USCE to read local {key}', lambda: receipt.is_file() and
                 receipt.read_text(encoding='ascii').strip() == str(sequence))

    return press, invitation


def run_owner(dart, invitation, press, call_room, windows=False, torrent=None):
    lines = queue.Queue()
    last_room = None
    mode = '--windows-game' if windows else '--game'
    package_config = ROOT / 'mobile/.dart_tool/package_config.json'
    flow = ['--install', invitation, str(torrent)] if torrent else [mode, invitation]
    with subprocess.Popen([dart, f'--packages={package_config}', 'tool/check_owner_flow.dart', *flow],
                          cwd=ROOT / 'mobile', stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True) as phone:
        def collect():
            for line in phone.stdout:
                lines.put(line.strip())
            lines.put(None)

        def expect(message):
            line = lines.get(timeout=20)
            if line == 'Unhandled exception:':
                detail = lines.get(timeout=3)
                raise AssertionError(f'Dart failed before {message!r}: {detail}')
            assert line == message, f'Expected {message!r} from Dart; got {line!r}'

        def send(message):
            phone.stdin.write(message + '\n')
            phone.stdin.flush()

        def screen(*names):
            def matches():
                nonlocal last_room
                last_room = call_room()
                return last_room if last_room['screen'] in names else None

            room = wait_for(f'game screen {names}', matches)
            print(f"Observed screen: {room['screen']}")
            return room

        threading.Thread(target=collect, daemon=True).start()
        try:
            expect('ready to confirm')
            # The real pairing popup defaults to No. Pass through SDL's local
            # directional/confirm inputs; neither HTTPS route can approve it.
            time.sleep(.35)
            press('Left')
            press('Return')
            send('confirmed')
            if torrent:
                while True:
                    line = lines.get(timeout=48)
                    if line is None:
                        break
                    print(line)
                assert phone.wait(timeout=5) == 0, 'Dart owner installation flow failed'
                return
            expect('Owner opened and dismissed the player invitation')
            expect('ready to start')
            expect('waiting for player setup')
            screen('player_setup')
            send('continue')
            expect('waiting for song completion')
            playing = screen('singing')
            assert playing['playing'] == {'title': 'Local room fixture', 'artist': 'USCE'}, playing
            after = screen('results', 'song_select')
            if after['screen'] == 'results':
                send('results')
                expect('results continued')
                after = screen('high_scores', 'song_select')
                send('high scores' if after['screen'] == 'high_scores' else 'song selection')
            else:
                send('song selection')
            expect('Owner finished the first song')
            screen('song_select')
            send('selected')
            expect('Owner started selected song')
            screen('singing')
            send('playing')
            expect('Owner interrupted singing to preview the song')
            screen('song_select')
            send('previewing')
            next_step = lines.get(timeout=20)
            if next_step == 'Owner started song before moving it to trash':
                screen('singing')
                send('playing again')
                expect('Owner moved the playing song to trash')
                screen('main_menu')
            else:
                assert next_step == 'Song helper unavailable for trash test', next_step
            expect('Dart owner client: pinned TLS, pairing, approval and start passed')
            assert phone.wait(timeout=5) == 0
            print('Built USCE completed browser request, Flutter owner control, singing, and return to song selection')
        except Exception:
            if last_room is not None:
                print(f'Last room state: {last_room}', file=sys.stderr)
            raise
        finally:
            if phone.poll() is None:
                phone.kill()


def stage_game(game, library, runtime):
    if sys.platform == 'win32':
        if library:
            raise ValueError('Pass the portable Windows package via --game, without --library')
        shutil.copytree(game.parent, runtime, dirs_exist_ok=True)
        return runtime / game.name
    if game.parent.name == 'MacOS' and game.parent.parent.name == 'Contents':
        bundle = game.parents[2]
        copy = runtime / bundle.name
        shutil.copytree(bundle, copy, symlinks=True)
        if library:
            shutil.copy2(library, copy / 'Contents/MacOS' / library.name)
        return copy / 'Contents/MacOS' / game.name
    if not library:
        raise ValueError('--library is required for an unpackaged game')
    shutil.copy2(game, runtime / game.name)
    shutil.copy2(library, runtime / library.name)
    for name in ('avatars', 'covers', 'fonts', 'help', 'languages', 'resources', 'sounds', 'themes', 'webs'):
        asset = game.parent / name
        if asset.is_dir():
            (runtime / name).symlink_to(asset, target_is_directory=True)
    return runtime / game.name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    windows = sys.platform == 'win32'
    parser.add_argument('--game', type=Path, default=Path('game/usce.exe' if windows else 'game/usce'))
    parser.add_argument('--library', type=Path, help='Native library to stage with an unpackaged game')
    parser.add_argument('--dart', help='Also complete the owner pairing and singing flow using this Dart SDK')
    parser.add_argument('--install-torrent', action='store_true',
                        help='Pair and install a local fixture instead of singing; requires Dart and Python libtorrent')
    args = parser.parse_args()
    if args.install_torrent and not args.dart:
        parser.error('--install-torrent requires --dart')
    if windows and args.dart and not Path(args.dart).suffix:
        # Python launches the Dart executable directly. On Windows a Flutter
        # checkout's bin/dart is a batch wrapper, not the executable.
        wrapper = Path(shutil.which(args.dart) or args.dart)
        sdk = wrapper.parent / 'cache/dart-sdk/bin/dart.exe'
        if sdk.is_file():
            args.dart = str(sdk)
    game = args.game.resolve()
    with tempfile.TemporaryDirectory(prefix='usce-local-game-', ignore_cleanup_errors=windows) as temp:
        root = Path(temp)
        runtime = root / 'game'
        runtime.mkdir()
        executable = stage_game(game, args.library, runtime)
        songs = root / 'songs'
        songs.mkdir()
        (songs / 'fixture.txt').write_text('#TITLE:Local room fixture\n#ARTIST:USCE\n#MP3:fixture.wav\n'
                                           '#BPM:120\n#GAP:0\n: 0 8 12 Test\n- 8\n: 12 12 12 end\nE\n', encoding='utf-8')
        with wave.open(str(songs / 'fixture.wav'), 'wb') as audio:
            audio.setparams((1, 2, 44100, 0, 'NONE', 'not compressed'))
            audio.writeframes(b'\0\0' * (4 * 44100))
        environment = {**os.environ, 'HOME': str(root), 'XDG_CONFIG_HOME': str(root / 'config'),
                       'XDG_DATA_HOME': str(root / 'data'), 'SDL_AUDIODRIVER': 'dummy'}
        # Windows SDL may report a dummy capture device. With zero local players
        # the selector starts at Phones only; one Left selects Lyrics only.
        (root / 'config.ini').write_text(f'[Game]\nLocalPlayers={0 if windows else -1}\n', encoding='utf-8')
        if windows:
            for name in ('APPDATA', 'LOCALAPPDATA', 'USERPROFILE'):
                environment[name] = str(root)
            environment['SDL_WINDOWS_DISABLE_THREAD_NAMING'] = '1'
        lines = queue.Queue()
        tail = deque(maxlen=20)
        if args.dart and not windows:
            press, captured_invitation = configure_local_keys(executable, runtime, environment)
        command = [str(executable), '-window', '--local-remote', '127.0.0.1',
                   '-songpath', str(songs), '-configfile', str(root / 'config.ini'),
                   '-scorefile', str(root / 'scores.db'), '--ignore-duplicate-song-warnings']
        if windows:
            # The box profile publishes its player invitation when the real
            # main menu is ready, including in GUI builds with no stdout.
            command.append('--karaoke-box')
        with subprocess.Popen(command, cwd=runtime, env=environment, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as process:
            def collect():
                for line in process.stdout:
                    tail.append(line.rstrip())
                    if line.startswith('Local player room: '):
                        lines.put(line.removeprefix('Local player room: ').strip())
                lines.put(None)

            threading.Thread(target=collect, daemon=True).start()
            try:
                if windows:
                    from local_remote_win_input import WindowsGameInput

                    inputs = WindowsGameInput(process)
                    wait_for('the Windows player-room listener', lambda: listener_ready(process), timeout=40)
                    wait_for('the Windows SDL window', inputs.window, timeout=15)
                    link = wait_for('the Windows player link', lambda: read_invitation(inputs.clipboard, False))
                    if args.dart:
                        inputs.press('Return')  # The player QR's default button opens owner pairing.
                else:
                    link = lines.get(timeout=40)
                assert link is not None, f'USCE exited before publishing a room link: {process.poll()}'
                invitation = urlsplit(link)
                code = parse_qs(invitation.fragment)['room'][0]
                assert re.fullmatch('[A-F0-9]{24}', code)
                base = f'{invitation.scheme}://{invitation.netloc}'
                with LOOPBACK_HTTP.open(base, timeout=5) as page:
                    assert b'UltraStar Player Room' in page.read()

                def call(route, values, token=None):
                    headers = {'Content-Type': 'application/json'}
                    if token:
                        headers['Authorization'] = 'Bearer ' + token
                    request = Request(base + '/api/v1/' + route, json.dumps(values).encode(), headers)
                    with LOOPBACK_HTTP.open(request, timeout=5) as response:
                        return json.load(response)

                token = call('join', {'code': code})['token']
                catalog = call('catalog', {'query': 'Local room fixture'}, token)
                assert catalog['total'] == 1, catalog
                song = catalog['songs'][0]
                request = call('request', {'catalogKey': song['catalogKey']}, token)
                assert call('room', {}, token)['requests'][0]['id'] == request['id']
                for route, payload in (('owner/control', {'command': 'menu.select'}), ('owner/invitePlayers', {})):
                    try:
                        call(route, payload, token)
                    except HTTPError as error:
                        assert error.code == 404
                    else:
                        raise AssertionError(f'Guest API accepted {route}')
                print('Built USCE served the player UI and accepted a request for a scanned song')
                if args.dart:
                    call_room = lambda: call('room', {}, token)
                    wait_for('main menu', lambda: call_room()['screen'] == 'main_menu')
                    if windows:
                        press = inputs.press
                        read_owner_link = inputs.clipboard
                    else:
                        press('F8')
                        read_owner_link = lambda: captured_invitation.read_text(encoding='ascii').strip() \
                            if captured_invitation.is_file() else None
                    invitation = wait_for('owner invitation', lambda: read_invitation(read_owner_link, True))
                    if args.install_torrent:
                        from local_remote_torrent_fixture import TITLE, song_torrent

                        assert call('catalog', {'query': TITLE}, token)['total'] == 0
                        with song_torrent(root) as (torrent, seed):
                            run_owner(args.dart, invitation, press, call_room, windows, torrent)
                            installed = songs / seed.name
                            for file in seed.iterdir():
                                assert (installed / file.name).read_bytes() == file.read_bytes()
                        catalog = call('catalog', {'query': TITLE}, token)
                        assert catalog['total'] == 1 and catalog['songs'][0]['title'] == TITLE, catalog
                        installed_request = call('request', {'catalogKey': catalog['songs'][0]['catalogKey']}, token)
                        room = call_room()
                        assert room['screen'] == 'main_menu', room
                        assert any(item['id'] == installed_request['id'] and item['available']
                                   for item in room['requests']), room
                        print('Installed chart and audio match seed; guest requested the song after refresh on the main menu')
                    else:
                        run_owner(args.dart, invitation, press, call_room, windows)
            except Exception:
                print('\n'.join(line for line in tail if not line.startswith('Local player room: ')),
                      file=sys.stderr)
                for name in ('Error.log', 'Session.log'):
                    log = runtime / name
                    if windows and log.is_file():
                        print(f'{name}:\n' + '\n'.join(log.read_text(encoding='utf-8', errors='replace')
                                                     .splitlines()[-20:]), file=sys.stderr)
                raise
            finally:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


if __name__ == '__main__':
    main()
