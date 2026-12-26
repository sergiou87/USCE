#!/usr/bin/env python3
"""Install the pinned upstream libtorrent wheel for the build host."""

import hashlib
from pathlib import Path
import platform
import subprocess
import sys
import sysconfig
import tempfile
from urllib.request import urlopen

VERSION = '2.1.3'
WHEELS = {
    ('darwin', 'arm64', 13): ('macosx_15_0_arm64', 'a4272d4b81175922b1103473c0cf053e2fb4439ed4004d101ac4225b4226921f'),
    ('darwin', 'x86_64', 13): ('macosx_15_0_x86_64', '7bad0a58bb3b66018e92be45a0e166b7fac74e3930758a929a12efdc72803a88'),
    ('win32', 'amd64', 13): ('win_amd64', 'a31158d5ab0f18be1e9f0fe1d06fc62bcb7a93c8216a3b77b5c91057e6a6331c'),
    ('linux', 'aarch64', 11): ('manylinux_2_17_aarch64.manylinux2014_aarch64', '43de595a413b35b97e871f2b4c3a754ea40ec918af1d472ec929506aeba40ab8'),
    ('linux', 'x86_64', 11): ('manylinux_2_17_x86_64.manylinux2014_x86_64', 'bde465295325b8146ddd7ca081f911c8934e1c6b14007f4f3909a4a75faef2cc'),
    ('linux', 'aarch64', 13): ('manylinux_2_17_aarch64.manylinux2014_aarch64', 'cdc139d7426b8722bacf6fa3c89616ade81ad4afb0dd2fa16f5f59405a5b046f'),
    ('linux', 'x86_64', 13): ('manylinux_2_17_x86_64.manylinux2014_x86_64', '3219a723733847967e597a149b6ad57e1e86c5279e12fadef8f99554aa403344'),
}


def main():
    # On Windows ARM64, platform.machine() reports the host even under x64
    # emulation. The wheel must match the running Python interpreter's ABI.
    machine = sysconfig.get_platform().removeprefix('win-') if sys.platform == 'win32' else platform.machine()
    key = (sys.platform, machine.lower(), sys.version_info.minor)
    if key not in WHEELS or sys.version_info.major != 3:
        raise SystemExit(f'No pinned libtorrent wheel for {key}. Use a supported build Python.')
    tag, expected_hash = WHEELS[key]
    python = f'cp3{sys.version_info.minor}'
    filename = f'libtorrent-{VERSION}-{python}-{python}-{tag}.whl'
    with tempfile.TemporaryDirectory(prefix='usce-libtorrent-') as temp:
        output = Path(temp) / filename
        digest = hashlib.sha256()
        url = f'https://github.com/arvidn/libtorrent/releases/download/v{VERSION}/{filename}'
        with urlopen(url, timeout=30) as response, output.open('wb') as wheel:
            for chunk in iter(lambda: response.read(65536), b''):
                digest.update(chunk)
                wheel.write(chunk)
        if digest.hexdigest() != expected_hash:
            raise RuntimeError('The libtorrent wheel did not match its pinned SHA-256')
        subprocess.run([sys.executable, '-m', 'pip', 'install', '--no-deps', str(output)], check=True)


if __name__ == '__main__':
    main()
