#!/usr/bin/env python3
"""Build a standalone song helper for the current desktop platform."""

import argparse
from importlib import metadata
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    entry = Path(__file__).with_name('song_helper.py').resolve()
    notices = []
    for package in ('libtorrent', 'pyinstaller'):
        distribution = metadata.distribution(package)
        licenses = [path for path in distribution.files or []
                    if path.name.lower().startswith(('license', 'copying'))]
        if not licenses:
            raise RuntimeError(f'Missing {package} license notices')
        for path in licenses:
            notices.append(f'--- {package} {distribution.version}: {path.name} ---\n'
                           + distribution.locate_file(path).read_text(encoding='utf-8', errors='replace'))
    with tempfile.TemporaryDirectory(prefix='usce-song-helper-') as temp:
        subprocess.run([sys.executable, '-m', 'PyInstaller', '--noconfirm', '--onefile',
                        '--name', 'usce-song-helper', '--distpath', str(output),
                        '--workpath', temp, '--specpath', temp, str(entry)], check=True)
    (output / 'usce-song-helper-notices.txt').write_text('\n\n'.join(notices) + '\n', encoding='utf-8')


if __name__ == '__main__':
    main()
