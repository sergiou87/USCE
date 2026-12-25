#!/usr/bin/env python3
"""Build a standalone song helper for the current desktop platform."""

import argparse
from importlib import metadata
from pathlib import Path
import subprocess
import sys
import sysconfig
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--notices-dir', type=Path)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    entry = Path(__file__).with_name('song_helper.py').resolve()
    notices = [f'--- {name} ---\n' + entry.with_name(file).read_text(encoding='utf-8')
               for name, file in [('libtorrent 2.1.3 (upstream COPYING)', 'libtorrent-COPYING.txt'),
                                  ('OpenSSL (libtorrent wheel)', 'openssl-LICENSE.txt'),
                                  ('Boost (libtorrent wheel)', 'boost-LICENSE.txt')]]
    for package in ('pyinstaller', 'altgraph', 'pyinstaller-hooks-contrib', 'packaging'):
        distribution = metadata.distribution(package)
        licenses = [distribution.locate_file(path) for path in distribution.files or []
                    if path.name.lower().startswith(('license', 'copying'))]
        if not licenses:
            # Some distro installations omit RECORD but retain dist-info licenses.
            info = distribution.locate_file(f'{package.replace("-", "_")}-{distribution.version}.dist-info')
            licenses = [path for path in info.rglob('*') if path.is_file()
                        and path.name.lower().startswith(('license', 'copying'))]
        if not licenses:
            raise RuntimeError(f'Missing {package} license notices')
        for path in licenses:
            notices.append(f'--- {package} {distribution.version}: {path.name} ---\n'
                           + path.read_text(encoding='utf-8', errors='replace'))
    with tempfile.TemporaryDirectory(prefix='usce-song-helper-') as temp:
        subprocess.run([sys.executable, '-m', 'PyInstaller', '--noconfirm', '--onefile',
                        '--name', 'usce-song-helper', '--distpath', str(output),
                        '--workpath', temp, '--specpath', temp, str(entry)], check=True)
    python_license = Path(sys.base_prefix) / 'LICENSE.txt'
    if not python_license.is_file():
        python_license = Path(sysconfig.get_path('stdlib')) / 'LICENSE.txt'
    if not python_license.is_file():
        version = '.'.join(map(str, sys.version_info[:2]))
        python_license = Path('/usr/share/doc/libpython' + version + '-stdlib', 'copyright')
    if not python_license.is_file():
        raise RuntimeError('Missing Python runtime license notices')
    notices.append('--- Python runtime ---\n' + python_license.read_text(encoding='utf-8', errors='replace'))
    notices_dir = args.notices_dir.resolve() if args.notices_dir else output
    notices_dir.mkdir(parents=True, exist_ok=True)
    (notices_dir / 'usce-song-helper-notices.txt').write_text('\n\n'.join(notices) + '\n', encoding='utf-8')
    binary = output / ('usce-song-helper.exe' if sys.platform == 'win32' else 'usce-song-helper')
    subprocess.run([str(binary), '--check-runtime'], check=True, timeout=30)


if __name__ == '__main__':
    main()
