#!/usr/bin/env python3
"""Run one song transfer and stream its status as newline-delimited JSON.

Adapted from Sergio Padrino's ultrastar-songs-finder downloads.py, aa0ef48.
"""

import argparse
import ctypes
import json
from pathlib import Path, PureWindowsPath
import shutil
import sys
import tempfile
from time import monotonic, sleep
import unicodedata

from song_trash import move_to_trash

TORRENT_LIMIT = 2 * 1024 * 1024
AUDIO = {'.mp3', '.ogg', '.wav', '.flac', '.m4a', '.aac', '.opus'}
MEDIA = AUDIO | {'.txt', '.jpg', '.jpeg', '.png', '.webp', '.bmp', '.mp4', '.avi',
                 '.mpg', '.mpeg', '.mkv', '.webm', '.mov', '.wmv', '.m4v'}
STAGING_DIRECTORY = '.ultrastar-staging'
TRASH_DIRECTORY = '.ultrastar-trash'
# https://github.com/ngosang/trackerslist/blob/master/trackers_best.txt (2027-01-01)
PUBLIC_TRACKERS = (
    'udp://open.stealth.si:80/announce',
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://open.demonii.com:1337/announce',
    'udp://open.tracker.cl:1337/announce',
    'udp://exodus.desync.com:6969/announce',
    'http://tracker.qu.ax:6969/announce',
    'udp://tracker.theoks.net:6969/announce',
    'udp://tracker-udp.gbitt.info:80/announce',
    'udp://tracker.startwork.cv:1337/announce',
    'udp://tracker.bittor.pw:1337/announce',
    'udp://tracker.corpscorp.online:80/announce',
    'http://tracker.dler.org:6969/announce',
    'http://tracker.dler.com:6969/announce',
    'http://tracker2.dler.org:80/announce',
    'udp://explodie.org:6969/announce',
    'https://tracker.aburaya.live:443/announce',
    'https://track3r.site:443/announce',
    'https://t1.hloli.org:443/announce',
    'http://tracker.edkj.club:6969/announce',
)


class JobFailed(Exception):
    pass


class JobCancelled(Exception):
    pass


def report(state, progress=0, message='', name=''):
    print(json.dumps({'state': state, 'progress': progress, 'message': message, 'name': name}), flush=True)


def safe_path(name):
    parts = name.replace('\\', '/').split('/')
    for part in parts:
        if (not part or part in ('.', '..') or part.endswith((' ', '.'))
                or any(c in '<>:"|?*' or ord(c) < 32 for c in part)
                or PureWindowsPath(part).is_reserved()
                or part.casefold() in {STAGING_DIRECTORY, TRASH_DIRECTORY}):
            raise JobFailed('The torrent contains an unsupported file name.')
    return Path(*parts)


def read_torrent(lt, torrent):
    with torrent.open('rb') as stream:
        data = stream.read(TORRENT_LIMIT + 1)
    if not 0 < len(data) <= TORRENT_LIMIT:
        raise JobFailed('Choose a .torrent file no larger than 2 MiB.')
    try:
        params = lt.load_torrent_buffer(data)
    except (RuntimeError, ValueError) as error:
        raise JobFailed('The uploaded file is not a valid torrent.') from error
    files = params.ti.files()
    if not 0 < files.num_files() <= 500 or not 0 < files.total_size() <= 1024**3:
        raise JobFailed('The torrent exceeds the limit of 500 files or 1 GiB.')
    paths = []
    seen = set()
    for index in range(files.num_files()):
        flags = files.file_flags(index)
        if flags & files.flag_symlink:
            raise JobFailed('The torrent contains a symbolic link.')
        if flags & files.flag_pad_file:
            continue
        path = safe_path(files.file_path(index))
        key = unicodedata.normalize('NFC', path.as_posix()).casefold()
        if key in seen:
            raise JobFailed('The torrent contains duplicate file names.')
        seen.add(key)
        paths.append(path)
    if not any(path.suffix.lower() == '.txt' for path in paths) or not any(
        path.suffix.lower() in AUDIO for path in paths
    ):
        raise JobFailed('The torrent does not contain a song chart and audio.')
    for key in seen:
        if any(parent.as_posix() in seen for parent in Path(key).parents):
            raise JobFailed('The torrent contains conflicting file and directory names.')
    return params, paths


def transfer(lt, params, temporary, stop, name, *, session=None, connect_peer=None):
    settings = {'enable_upnp': False, 'enable_natpmp': False, 'enable_lsd': False,
                'ssrf_mitigation': True, 'no_connect_privileged_ports': True,
                'listen_interfaces': '0.0.0.0:0,[::]:0', 'announce_to_all_tiers': True}
    if session is None:
        session = lt.session(settings)
    params.save_path = str(temporary)
    handle = session.add_torrent(params)
    try:
        if connect_peer is not None:
            handle.connect_peer(connect_peer)
        last_progress = -1
        deadline = monotonic() + 300
        while True:
            stop()
            status = handle.status()
            if status.errc.value():
                raise JobFailed('The torrent client could not download this package.')
            if status.is_seeding:
                return
            if status.total_wanted_done > last_progress:
                last_progress = status.total_wanted_done
                deadline = monotonic() + 300
            if monotonic() >= deadline:
                raise JobFailed('No download progress for five minutes. The torrent may have no seeds.')
            report('downloading', int(status.progress * 100), f'Peers: {status.num_peers}', name)
            sleep(.5)
    finally:
        session.remove_torrent(handle)


def add_public_trackers(params):
    if params.ti.priv():
        return
    trackers = list(params.trackers)
    original = set(trackers)
    tracker_tiers = list(params.tracker_tiers)
    tracker_tiers.extend([0] * (len(trackers) - len(tracker_tiers)))
    # Use a separate tier so the original trackers remain intact.
    tier = max(tracker_tiers, default=-1) + 1
    for url in PUBLIC_TRACKERS:
        if url not in original:
            trackers.append(url)
            tracker_tiers.append(tier)
    params.trackers = trackers
    params.tracker_tiers = tracker_tiers


def private_directory(root, name):
    directory = root / name
    directory.mkdir(mode=0o700, exist_ok=True)
    if directory.is_symlink() or directory.resolve() != directory:
        raise JobFailed('The song storage directory must be inside the configured library.')
    return directory


def rename_exclusive(source, destination):
    if sys.platform == 'win32':
        source.rename(destination)  # Windows rename rejects an existing destination.
        return
    libc = ctypes.CDLL(None, use_errno=True)
    source_bytes = bytes(source)
    destination_bytes = bytes(destination)
    if sys.platform == 'darwin':
        result = libc.renamex_np(source_bytes, destination_bytes, 0x4)  # RENAME_EXCL
    elif sys.platform.startswith('linux') and hasattr(libc, 'renameat2'):
        result = libc.renameat2(-100, source_bytes, -100, destination_bytes, 1)  # RENAME_NOREPLACE
    else:
        raise JobFailed('Atomic song installation is unavailable on this system.')
    if result != 0:
        error = ctypes.get_errno()
        raise OSError(error, 'Could not move song without overwriting files')


def install(source, folder, name, paths, stop):
    destination = folder / name
    if destination.exists() or destination.is_symlink():
        raise JobFailed('A song folder with the same name already exists.')
    stage_root = private_directory(folder, STAGING_DIRECTORY)
    with tempfile.TemporaryDirectory(prefix='install-', dir=stage_root) as temporary:
        staged = Path(temporary) / 'song'
        for path in paths:
            stop()
            if path.suffix.lower() not in MEDIA:
                continue
            relative = Path(*path.parts[1:]) if path.parts[0] == name and len(path.parts) > 1 else path
            original = source / path
            if not original.is_file() or original.is_symlink() or original.resolve() != original:
                raise JobFailed('The downloaded package contains an unsafe file.')
            target = staged / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(original, target)
        stop()
        rename_exclusive(staged, destination)


def handle_download(args):
    def stop():
        if args.cancel.exists():
            raise JobCancelled

    stop()
    try:
        import libtorrent as lt
    except ImportError as error:
        raise JobFailed('The required libtorrent component is unavailable.') from error
    folder = args.folder.resolve(strict=True)
    if not folder.is_dir():
        raise JobFailed('The configured song folder does not exist.')
    report('connecting')
    params, paths = read_torrent(lt, args.torrent)
    name = params.ti.name()
    if len(safe_path(name).parts) != 1:
        raise JobFailed('The torrent name is not a single song folder.')
    with tempfile.TemporaryDirectory(prefix='transfer-', dir=args.torrent.parent) as temporary:
        source = Path(temporary).resolve()
        add_public_trackers(params)
        transfer(lt, params, source, stop, name)
        report('waiting_to_install', 100, name=name)
        while not args.install_permit.exists():
            stop()
            sleep(.05)
        report('installing', 100, name=name)
        install(source, folder, name, paths, stop)
    report('done', 100, name=name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--folder', type=Path)
    parser.add_argument('--torrent', type=Path)
    parser.add_argument('--install-permit', type=Path)
    parser.add_argument('--trash', type=Path)
    parser.add_argument('--revision')
    parser.add_argument('--root', action='append', type=Path, default=[])
    parser.add_argument('--cancel', type=Path, required=True)
    if sys.argv[1:] == ['--check-runtime']:
        import libtorrent
        session = libtorrent.session({'listen_interfaces': '127.0.0.1:0', 'enable_dht': False,
                                      'enable_lsd': False, 'enable_upnp': False, 'enable_natpmp': False})
        del session
        print(f'libtorrent {libtorrent.version}')
        return 0
    args = parser.parse_args()
    try:
        if args.trash and args.revision and args.root:
            def stop():
                if args.cancel.exists():
                    raise JobCancelled

            # TXT headers are the supported USCE chart format. Never treat a
            # media reference as permission to move a second chart.
            move_to_trash(args.trash, args.revision, args.root, MEDIA - {'.txt'},
                          private_directory, rename_exclusive, stop)
            report('done', 100, name=args.trash.stem)
        elif args.folder and args.torrent and args.install_permit:
            handle_download(args)
        else:
            raise JobFailed('The song helper received an incomplete job.')
    except JobCancelled:
        report('cancelled')
    except JobFailed as error:
        report('error', message=str(error))
        return 1
    except ValueError as error:
        report('error', message=str(error))
        return 1
    except (OSError, RuntimeError):
        report('error', message='The song helper could not download or save the files.')
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
