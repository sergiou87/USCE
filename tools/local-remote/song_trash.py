"""Recoverable deletion of a library chart and demonstrably unshared media.

Adapted from Sergio Padrino's ultrastar-songs-finder library.py, aa0ef48.
"""

from hashlib import sha256
import os
from pathlib import Path
import re
from tempfile import mkdtemp

MEDIA_FIELDS = {'MP3', 'AUDIO', 'COVER', 'BACKGROUND', 'VIDEO', 'PREVIEW', 'VOCALS',
                'INSTRUMENTAL', 'KARAOKE', 'JACKET'}
ENCODING = re.compile(rb'^#ENCODING:[ \t]*([\w-]+)', re.IGNORECASE | re.MULTILINE)


def revision(chart):
    digest = sha256()
    with chart.open('rb') as stream:
        for chunk in iter(lambda: stream.read(65536), b''):
            digest.update(chunk)
    return digest.hexdigest()


def references(chart):
    with chart.open('rb') as stream:
        data = stream.read(65537)
    if data.startswith((b'\xff\xfe', b'\xfe\xff')):
        text = data.decode('utf-16')
    else:
        encoding = ENCODING.search(data)
        text = data.decode(encoding[1].decode('ascii') if encoding else 'utf-8-sig')
    targets = set()
    ended = len(data) < 65537
    for line in text.splitlines():
        if line.startswith((': ', '* ', 'F ', 'R ', 'G ', 'P1', 'P2')):
            ended = True
            break
        if not line.startswith('#'):
            continue
        key, _, value = line[1:].partition(':')
        if key.strip().upper() not in MEDIA_FIELDS or not value.strip():
            continue
        target = Path(value.strip().replace('\\', '/'))
        targets.add((chart.parent / target).resolve())
    if not ended:
        raise ValueError('Cannot check references in an incomplete chart header')
    return targets


def charts(roots, private):
    def fail(error):
        raise error

    for root in roots:
        for directory, subfolders, files in os.walk(root, onerror=fail):
            subfolders[:] = [name for name in subfolders if name.casefold() not in private]
            if any((Path(directory) / name).is_symlink() for name in subfolders):
                raise ValueError('Cannot rule out references in linked song directories')
            for name in files:
                path = Path(directory) / name
                if path.suffix.lower() == '.txt':
                    if path.is_symlink():
                        raise ValueError('Cannot rule out references in a linked chart')
                    yield path


def move_to_trash(chart, approved_revision, roots, media, private_directory, rename, stop):
    absolute = chart.absolute()
    if chart.suffix.lower() != '.txt' or absolute.resolve(strict=True) != absolute:
        raise ValueError('Only regular, unlinked song charts can be removed')
    roots = [root.resolve(strict=True) for root in roots]
    containing = [root for root in roots if absolute != root and absolute.is_relative_to(root)]
    private = {'.ultrastar-trash', '.ultrastar-staging'}
    if not containing:
        raise ValueError('The chart is outside the configured song library')
    root = max(containing, key=lambda value: len(value.parts))
    if any(part.casefold() in private for part in absolute.relative_to(root).parts):
        raise ValueError('The chart is already in private song storage')
    if revision(absolute) != approved_revision:
        raise ValueError('The chart changed. Refresh the song library and try again.')

    exclusive = set()
    try:
        exclusive = {path for path in references(absolute) if path.parent == absolute.parent
                     and path.suffix.lower() in media and path.is_file() and not path.is_symlink()
                     and path.stat().st_nlink == 1}
        for other in charts(roots, private):
            stop()
            if not exclusive:
                break
            if other != absolute:
                exclusive.difference_update(references(other))
    except (OSError, ValueError, RuntimeError):
        # A chart we cannot read could use any of the files. Keep the media.
        exclusive.clear()

    stop()
    if revision(absolute) != approved_revision:
        raise ValueError('The chart changed. Refresh the song library and try again.')
    trash = private_directory(root, '.ultrastar-trash')
    destination = Path(mkdtemp(prefix='song-', dir=trash))
    moved = []
    try:
        for source in [absolute, *sorted(exclusive)]:
            target = destination / source.relative_to(root)
            target.parent.mkdir(parents=True, exist_ok=True)
            rename(source, target)
            moved.append((source, target))
    except OSError:
        for source, target in reversed(moved):
            try:
                rename(target, source)
            except OSError:
                # Preserve either version without overwriting a file restored
                # concurrently. The restorable relative path remains in trash.
                pass
        raise
