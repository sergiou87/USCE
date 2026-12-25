#!/usr/bin/env python3
"""Run the local request and browser API fixtures against the staged native ABI."""

import argparse
import http.client
import json
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading


def read_line(stream):
    lines = queue.Queue()
    threading.Thread(target=lambda: lines.put(stream.readline()), daemon=True).start()
    return lines.get(timeout=8).strip()


def run_room(fixture, library):
    with subprocess.Popen([str(fixture), str(library)], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True) as process:
        try:
            port, code = read_line(process.stdout).split()

            def call(route, data=None, token=None, origin=None):
                connection = http.client.HTTPConnection('127.0.0.1', int(port), timeout=3)
                try:
                    if data is None:
                        connection.request('GET', route)
                    else:
                        headers = {'Content-Type': 'application/json'}
                        if token:
                            headers['Authorization'] = 'Bearer ' + token
                        if origin:
                            headers['Origin'] = origin
                        connection.request('POST', '/api/v1/' + route, json.dumps(data), headers)
                    response = connection.getresponse()
                    body = response.read()
                    if data is not None:
                        body = json.loads(body)
                    return response.status, body
                finally:
                    connection.close()

            assert call('/') == (200, b'room HTML')
            assert call('/room.js') == (200, b'room JS')
            assert call('catalog', {}) == (401, {'error': 'join_required'})
            assert call('join', {'code': code}, origin='http://other.test')[0] == 403
            assert call('join', {'code': 'wrong'})[0] == 403
            status, joined = call('join', {'code': code})
            assert status == 201
            player = joined['token']
            other = call('join', {'code': code})[1]['token']
            assert player != other
            assert call('approve', {'id': 1}, player)[0] == 404
            status, catalog = call('catalog', {}, player)
            assert status == 200 and catalog['total'] == 1
            assert catalog['songs'] == [{'catalogKey': 'first', 'title': 'First title', 'artist': 'Artist'}]
            assert call('request', {'catalogKey': 'missing'}, player)[0] == 404
            status, request = call('request', {'catalogKey': 'first'}, player)
            assert status == 200
            assert call('request', {'catalogKey': 'first'}, other) == (200, request)
            for token in (player, player, other):
                assert call('vote', {**request, 'active': True}, token)[0] == 200
            item = call('room', {}, player)[1]['requests'][0]
            assert item['votes'] == 2 and not item['approved'] and item['available']

            process.stdin.write('clear\n')
            process.stdin.flush()
            assert read_line(process.stdout) == 'cleared'
            assert not call('room', {}, player)[1]['requests'][0]['available']
            assert call('catalog', {'snapshotId': catalog['snapshotId']}, player)[1]['error'] == 'snapshot_changed'

            process.stdin.close()
            assert process.wait(timeout=5) == 0
        finally:
            if process.poll() is None:
                process.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fpc', default='fpc')
    parser.add_argument('--library', type=Path, required=True)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    extension = '.exe' if sys.platform == 'win32' else ''
    with tempfile.TemporaryDirectory(prefix='usce-local-room-') as output:
        for name in ('local_song_requests_test', 'local_player_room_fixture'):
            subprocess.run([args.fpc, '-Cr', '-Co', '-Fu' + str(root / 'src/base'),
                            '-FU' + output, '-FE' + output, str(root / 'tools/tests' / (name + '.pas'))],
                           check=True, timeout=60)
        subprocess.run([str(Path(output) / ('local_song_requests_test' + extension))], check=True, timeout=15)
        run_room(Path(output) / ('local_player_room_fixture' + extension), args.library.resolve())
        print('Local player room: HTTP join, requests, voting, catalog refresh and shutdown passed')


if __name__ == '__main__':
    main()
