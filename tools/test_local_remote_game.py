#!/usr/bin/env python3
"""Smoke-test a built game with its staged native transport and player assets."""

import argparse
import os
from pathlib import Path
import queue
import re
import shutil
import subprocess
import tempfile
import threading
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request, urlopen
import wave
import json


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--game', type=Path, default=Path('game/usce'))
    parser.add_argument('--library', type=Path, required=True)
    args = parser.parse_args()
    game = args.game.resolve()
    with tempfile.TemporaryDirectory(prefix='usce-local-game-') as temp:
        root = Path(temp)
        runtime = root / 'game'
        runtime.mkdir()
        shutil.copy2(game, runtime / game.name)
        shutil.copy2(args.library, runtime / args.library.name)
        for name in ('avatars', 'covers', 'fonts', 'help', 'languages', 'resources', 'sounds', 'themes', 'webs'):
            asset = game.parent / name
            if asset.is_dir():
                (runtime / name).symlink_to(asset, target_is_directory=True)
        songs = root / 'songs'
        songs.mkdir()
        (songs / 'fixture.txt').write_text('#TITLE:Local room fixture\n#ARTIST:USCE\n#MP3:fixture.wav\n'
                                           '#BPM:120\n#GAP:0\n: 0 4 12 Test\nE\n', encoding='utf-8')
        with wave.open(str(songs / 'fixture.wav'), 'wb') as audio:
            audio.setparams((1, 2, 44100, 0, 'NONE', 'not compressed'))
            audio.writeframes(b'\0\0' * 44100)
        environment = {**os.environ, 'HOME': str(root), 'XDG_CONFIG_HOME': str(root / 'config'),
                       'XDG_DATA_HOME': str(root / 'data'), 'SDL_AUDIODRIVER': 'dummy'}
        lines = queue.Queue()
        command = [str(runtime / game.name), '-windowed', '--local-remote', '127.0.0.1',
                   '-songpath', str(songs), '-configfile', str(root / 'config.ini'),
                   '-scorefile', str(root / 'scores.db'), '--ignore-duplicate-song-warnings']
        with subprocess.Popen(command, cwd=runtime, env=environment, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as process:
            def collect():
                for line in process.stdout:
                    if line.startswith('Local player room: '):
                        lines.put(line.removeprefix('Local player room: ').strip())
                lines.put(None)

            threading.Thread(target=collect, daemon=True).start()
            try:
                link = lines.get(timeout=40)
                assert link is not None, f'USCE exited before publishing a room link: {process.poll()}'
                invitation = urlsplit(link)
                code = parse_qs(invitation.fragment)['room'][0]
                assert re.fullmatch('[A-F0-9]{24}', code)
                base = f'{invitation.scheme}://{invitation.netloc}'
                with urlopen(base, timeout=5) as page:
                    assert b'UltraStar Player Room' in page.read()

                def call(route, values, token=None):
                    headers = {'Content-Type': 'application/json'}
                    if token:
                        headers['Authorization'] = 'Bearer ' + token
                    request = Request(base + '/api/v1/' + route, json.dumps(values).encode(), headers)
                    with urlopen(request, timeout=5) as response:
                        return json.load(response)

                token = call('join', {'code': code})['token']
                catalog = call('catalog', {'query': 'Local room fixture'}, token)
                assert catalog['total'] == 1, catalog
                song = catalog['songs'][0]
                request = call('request', {'catalogKey': song['catalogKey']}, token)
                assert call('room', {}, token)['requests'][0]['id'] == request['id']
                print('Built USCE served the player UI and accepted a request for a scanned song')
            finally:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()


if __name__ == '__main__':
    main()
