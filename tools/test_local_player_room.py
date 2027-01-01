#!/usr/bin/env python3
"""Run the local request and browser API fixtures against the staged native ABI."""

import argparse
import base64
import hashlib
import http.client
import json
from pathlib import Path
import queue
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse


def read_line(stream):
    lines = queue.Queue()
    threading.Thread(target=lambda: lines.put(stream.readline()), daemon=True).start()
    return lines.get(timeout=8).strip()


def run_room(fixture, library, state, helper, dart, mobile):
    cover_bytes = b'\x89PNG\r\n\x1a\n' + b'fixture' * (80 * 1024)
    (helper.parent / 'cover.png').write_bytes(cover_bytes)
    with subprocess.Popen([str(fixture), str(library), str(state), str(helper), str(helper.parent)], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True) as process:
        try:
            port, code = read_line(process.stdout).split()

            def game(command):
                process.stdin.write(command + '\n')
                process.stdin.flush()
                return read_line(process.stdout)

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
                    if data is not None and response.getheader('Content-Type', '').startswith('application/json'):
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
            guest_id = joined['guest']['id']
            other = call('join', {'code': code})[1]['token']
            assert player != other
            assert call('approve', {'id': 1}, player)[0] == 404
            status, catalog = call('catalog', {}, player)
            assert status == 200 and catalog['total'] == 1
            assert catalog['songs'] == [{'catalogKey': 'first', 'title': 'First title', 'artist': 'Artist', 'hasCover': True}]
            assert call('songCover', {'catalogKey': 'first'})[0] == 401
            assert call('songCover', {'catalogKey': 'first'}, player) == (200, cover_bytes)
            assert call('songCover', {'catalogKey': '../cover.png'}, player)[0] == 404
            assert call('catalog', {'query': 'ARTIST'}, player)[1]['total'] == 1
            assert call('catalog', {'query': 'another title'}, player)[1]['total'] == 0
            assert call('request', {'catalogKey': 'missing'}, player)[0] == 404
            status, request = call('request', {'catalogKey': 'first'}, player)
            assert status == 200
            assert call('request', {'catalogKey': 'first'}, other) == (200, request)
            for token in (player, player, other):
                assert call('vote', {**request, 'active': True}, token)[0] == 200
            item = call('room', {}, player)[1]['requests'][0]
            assert item['votes'] == 2 and not item['approved'] and item['available']
            assert item['voted']
            newcomer = call('join', {'code': code})[1]['token']
            assert not call('room', {}, newcomer)[1]['requests'][0]['voted']

            invitation = None
            for _ in range(4):
                invitation = urllib.parse.urlparse(game('pair'))
                if invitation.port:
                    break
            assert invitation.port and invitation.scheme == 'https'
            fields = urllib.parse.parse_qs(invitation.fragment)

            def owner_call(route, data, token=None):
                context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                context.check_hostname = False
                context.verify_mode = ssl.CERT_NONE
                connection = http.client.HTTPSConnection('127.0.0.1', invitation.port,
                                                            timeout=3, context=context)
                try:
                    connection.connect()
                    fingerprint = hashlib.sha256(connection.sock.getpeercert(binary_form=True)).hexdigest()
                    assert fingerprint == fields['pin'][0]
                    is_file = isinstance(data, bytes)
                    headers = {'Content-Type': 'application/x-bittorrent' if is_file else 'application/json'}
                    if token:
                        headers['Authorization'] = 'Bearer ' + token
                    connection.request('POST', '/api/v1/owner/' + route, data if is_file else json.dumps(data), headers)
                    response = connection.getresponse()
                    return response.status, json.loads(response.read())
                finally:
                    connection.close()

            assert owner_call('room', {}, player)[0] == 401
            assert owner_call('pair', {'code': code})[0] == 403
            status, claim = owner_call('pair', {'code': fields['code'][0]})
            assert status == 202
            assert owner_call('complete', claim) == (202, {'status': 'awaiting_confirmation'})
            assert game('confirm') == 'confirmed'
            status, paired = owner_call('complete', claim)
            assert status == 200
            owner = paired['token']
            assert call('guestControl', {'command': 'menu.right'}, player)[0] == 403
            assert call('guestPlaySong', {'catalogKey': 'first'}, player)[0] == 403
            assert call('guestPresentSong', {'catalogKey': 'first'}, player)[0] == 403
            assert call('guestControl', {'command': 'song.random'}, player)[0] == 403
            assert owner_call('guestPermissions', {'id': guest_id, 'controller': True}, player)[0] == 401
            assert len(owner_call('guests', {}, owner)[1]['guests']) == 3
            assert owner_call('guestPermissions', {'id': guest_id, 'controller': True, 'playSong': False, 'random': True}, owner)[0] == 200
            assert call('room', {}, player)[1]['guest'] == {
                'id': guest_id, 'controller': True, 'playSong': False, 'random': True, 'present': False,
            }
            assert call('guestControl', {'command': 'menu.right'}, other)[0] == 403
            assert call('guestControl', {'command': 'continuous.skip'}, player)[0] == 403
            assert call('guestControl', {'command': 'owner/download'}, player)[0] == 400
            assert call('guestPlaySong', {'catalogKey': 'first'}, player)[0] == 403
            status, delegated = call('guestControl', {'command': 'menu.right'}, player)
            assert status == 202 and call('guestCommand', delegated, other)[0] == 404
            assert game('command') == 'menu.right'
            assert call('guestCommand', delegated, player) == (200, {'status': 'accepted'})
            status, random_song = call('guestControl', {'command': 'song.random'}, player)
            assert status == 202
            assert owner_call('guestPermissions', {'id': guest_id, 'controller': False, 'playSong': True, 'random': False}, owner)[0] == 200
            assert game('command') == 'waiting'
            assert call('guestCommand', random_song, player) == (200, {'status': 'permission_required'})
            assert call('guestControl', {'command': 'song.random'}, player)[0] == 403
            assert call('guestPlaySong', {'catalogKey': 'missing'}, player)[0] == 404
            status, play_song = call('guestPlaySong', {'catalogKey': 'first'}, player)
            assert status == 202 and game('command') == 'song.start'
            assert call('guestCommand', play_song, player) == (200, {'status': 'accepted'})
            assert owner_call('playSong', {'catalogKey': 'missing'}, owner)[0] == 404
            assert owner_call('playSong', {'catalogKey': 'first'}, player)[0] == 401
            status, owner_play = owner_call('playSong', {'catalogKey': 'first'}, owner)
            assert status == 202 and game('defer-present') == 'deferred'
            assert game('command') == 'waiting'
            assert game('selector-ready') == 'song.start'
            assert owner_call('command', owner_play, owner) == (200, {'status': 'accepted'})
            assert owner_call('guestPermissions', {
                'id': guest_id, 'controller': False, 'playSong': False, 'random': False, 'present': True,
            }, owner)[0] == 200
            assert call('guestPlaySong', {'catalogKey': 'first'}, player)[0] == 403
            assert call('guestPresentSong', {'catalogKey': 'missing'}, player)[0] == 404
            assert call('guestPresentSong', {'catalogKey': 'first'}, other)[0] == 403
            status, present_song = call('guestPresentSong', {'catalogKey': 'first'}, player)
            assert status == 202 and game('command') == 'song.select'
            assert call('guestCommand', present_song, player) == (200, {'status': 'accepted'})
            status, owner_present = owner_call('presentSong', {'catalogKey': 'first'}, owner)
            assert status == 202 and game('defer-present') == 'deferred'
            assert game('command') == 'waiting'
            assert game('selector-ready') == 'song.select'
            assert owner_call('command', owner_present, owner) == (200, {'status': 'accepted'})
            status, present_song = call('guestPresentSong', {'catalogKey': 'first'}, player)
            assert status == 202 and game('defer-present') == 'deferred'
            assert owner_call('guestPermissions', {
                'id': guest_id, 'controller': False, 'playSong': False, 'random': False, 'present': False,
            }, owner)[0] == 200
            assert game('selector-ready') == 'waiting'
            assert call('guestCommand', present_song, player) == (200, {'status': 'permission_required'})
            status, owner_random = owner_call('control', {'command': 'song.random'}, owner)
            assert status == 202 and game('defer-present') == 'deferred'
            assert game('command') == 'waiting'
            assert game('selector-ready') == 'song.random'
            assert owner_call('command', owner_random, owner) == (200, {'status': 'accepted'})
            assert owner_call('complete', claim)[0] == 403
            assert owner_call('songCover', {'catalogKey': 'first'}, owner) == (
                200, {'cover': base64.b64encode(cover_bytes).decode('ascii')})
            credentials = {'action': 'sign_in', 'username': 'fixture user', 'password': 'fixture-"password"/with symbols'}
            assert call('owner/catalogAccountAction', credentials, player)[0] == 404
            assert owner_call('catalogAccountAction', credentials, player)[0] == 401
            assert owner_call('catalogAccountAction', {'action': 'sign_in'}, owner)[0] == 400

            def account_action(args, expected):
                assert owner_call('catalogAccountAction', args, owner) == (202, {'state': 'working'})
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    status, data = owner_call('catalogAccount', {}, owner)
                    assert status == 200
                    if data['state'] != 'working':
                        assert data == {'state': expected}
                        return
                    time.sleep(.025)
                raise AssertionError('Catalog account action did not finish')

            account_action({'action': 'status'}, 'signed_out')
            account_action(credentials, 'signed_in')
            song_id = '00000000-0000-0000-0000-000000000001'
            assert owner_call('espanaCatalog', {}, owner) == (200, {
                'songs': [{'title': 'Fixture catalog song', 'artist': 'Fixture artist', 'id': song_id, 'cover': 'Y292ZXI='}],
                'page': 1, 'next': True,
            })
            assert owner_call('espanaCatalog', {}, player)[0] == 401
            account_action({'action': 'search', 'field': 'artist', 'query': 'Fixture artist', 'page': 2}, 'signed_in')
            assert owner_call('espanaCatalog', {}, owner)[1]['page'] == 2
            account_action({'action': 'search', 'field': 'all', 'query': 'Fixture comment', 'page': 3}, 'signed_in')
            assert owner_call('espanaCatalog', {}, owner)[1]['page'] == 3
            account_action({'action': 'status'}, 'signed_in')
            assert owner_call('catalogAccountAction', {'action': 'verify'}, owner)[0] == 400
            account_action({'action': 'sign_out'}, 'signed_out')
            assert owner_call('espanaCatalog', {}, owner) == (200, {'songs': []})
            assert owner_call('start', request, owner)[0] == 409
            assert owner_call('approve', request, owner)[1]['requests'][0]['approved']
            status, command = owner_call('start', request, owner)
            assert status == 202
            assert game('start') == 'accepted'
            assert owner_call('command', command, owner) == (200, {'status': 'accepted'})
            assert call('room', {}, player)[1]['requests'] == []
            assert owner not in state.read_text(encoding='utf-8')
            assert call('request', {'catalogKey': 'first'}, player)[0] == 200

            def download_state(expected, job_id=None):
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    status, data = owner_call('downloads', {}, owner)
                    assert status == 200 and data['available']
                    job = data['jobs'][0] if job_id is None else next(
                        item for item in data['jobs'] if item['id'] == job_id)
                    if job['state'] == expected:
                        return job
                    if job['state'] == 'error':
                        raise AssertionError(job)
                    time.sleep(.025)
                raise AssertionError(f'Expected download state {expected}, last seen {job}')

            account_action(credentials, 'signed_in')
            assert call('espanaSearch', {'query': 'Fixture comment', 'field': 'all'}, player)[0] == 202
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                result = call('espanaResults', {}, player)[1]
                if result['state'] != 'working':
                    break
                time.sleep(.025)
            assert result['state'] == 'signed_in' and result['songs'][0]['cover'] == 'Y292ZXI='
            assert call('espanaResults', {}, other)[1]['state'] == 'expired'
            assert call('requestDownload', {'id': song_id}, player)[0] == 200
            assert call('requestDownload', {'id': song_id}, player)[0] == 200
            assert owner_call('downloads', {}, owner)[1]['jobs'] == []
            pending = owner_call('downloadRequests', {}, owner)[1]['requests']
            assert len(pending) == 1 and 'download' not in pending[0]
            account_action({'action': 'install_request', 'id': song_id}, 'install_queued')
            assert owner_call('downloadRequests', {}, owner)[1]['requests'] == []
            assert download_state('refreshing')['progress'] == 100
            assert owner_call('downloads', {}, owner)[1]['jobs'][0]['cover'] == 'Y292ZXI='
            assert game('refresh') == 'refreshed'
            assert download_state('done')['name'] == 'Fixture'

            assert owner_call('download', b'install', player)[0] == 401
            for _ in range(5):
                assert owner_call('download', b'cancel', owner)[0] == 202
            active = [job['id'] for job in owner_call('downloads', {}, owner)[1]['jobs'][:5]]
            assert len(set(active)) == 5
            for job_id in active:
                download_state('downloading', job_id)

            status, data = owner_call('download', b'cancel', owner)
            assert status == 202
            queued = data['jobs'][5]
            assert queued['state'] == 'queued'
            assert owner_call('cancelDownload', {'id': queued['id']}, owner)[0] == 200
            assert all(job['id'] != queued['id'] for job in owner_call('downloads', {}, owner)[1]['jobs'])

            assert owner_call('download', b'install', owner)[0] == 202
            first = owner_call('downloads', {}, owner)[1]['jobs'][5]['id']
            assert owner_call('cancelDownload', {'id': active[0]}, owner)[0] == 200
            download_state('cancelled', active[0])
            assert download_state('refreshing', first)['progress'] == 100
            status, data = owner_call('download', b'install', owner)
            assert status == 202
            waiting = data['jobs'][5]['id']
            download_state('waiting_to_install', waiting)
            download_state('refreshing', first)
            for job_id in active[1:]:
                assert owner_call('cancelDownload', {'id': job_id}, owner)[0] == 200
                download_state('cancelled', job_id)
            assert game('refresh') == 'refreshed'
            download_state('refreshing', waiting)
            assert game('refresh') == 'refreshed'
            download_state('done', waiting)
            download_state('done', first)
            private_song = owner_call('library', {}, owner)[1]['songs'][0]
            assert private_song['revision'] == 'a' * 40
            assert owner_call('trash', private_song, player)[0] == 401
            assert owner_call('trash', {'catalogKey': 'first', 'revision': 'invalid'}, owner)[0] == 404
            status, deletion = owner_call('trash', private_song, owner)
            assert status == 202
            assert game('trash') == 'accepted'
            assert owner_call('command', deletion, owner) == (200, {'status': 'accepted'})
            assert download_state('refreshing')['kind'] == 'trash'
            assert game('refresh') == 'refreshed'
            assert download_state('done')['kind'] == 'trash'

            if dart:
                dart_invitation = game('pair')
                with subprocess.Popen([dart, 'run', 'tool/check_owner_flow.dart', dart_invitation],
                                      cwd=mobile, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                      text=True) as phone:
                    try:
                        assert read_line(phone.stdout) == 'ready to confirm'
                        assert game('confirm') == 'confirmed'
                        phone.stdin.write('confirmed\n')
                        phone.stdin.flush()
                        assert read_line(phone.stdout) == 'ready to start'
                        for _ in range(20):
                            reply = game('start-if-ready')
                            if reply == 'accepted':
                                break
                        assert reply == 'accepted'
                        print(read_line(phone.stdout))
                        assert phone.wait(timeout=5) == 0
                    finally:
                        if phone.poll() is None:
                            phone.kill()
                assert owner_call('room', {}, owner)[0] == 401
                assert call('request', {'catalogKey': 'first'}, player)[0] == 200

            assert game('clear') == 'cleared'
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
    parser.add_argument('--dart', help='Also run the actual Flutter owner API adapter with Dart')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    extension = '.exe' if sys.platform == 'win32' else ''
    with tempfile.TemporaryDirectory(prefix='usce-local-room-') as output:
        for name in ('local_song_requests_test', 'local_player_room_fixture', 'local_song_helper_fixture'):
            subprocess.run([args.fpc, '-Cr', '-Co', '-Fu' + str(root / 'src/base'),
                            '-FU' + output, '-FE' + output, str(root / 'tools/tests' / (name + '.pas'))],
                           check=True, timeout=60)
        subprocess.run([str(Path(output) / ('local_song_requests_test' + extension))], check=True, timeout=15)
        run_room(Path(output) / ('local_player_room_fixture' + extension), args.library.resolve(),
                 Path(output) / 'state' / 'owner.json', Path(output) / ('local_song_helper_fixture' + extension),
                 args.dart, root / 'mobile')
        print('Local player room: guest voting, pinned TLS, local owner confirmation, catalog account, approved start, '
              'download worker, catalog refresh and shutdown passed')


if __name__ == '__main__':
    main()
