"""Verify a real transfer using only a generated loopback torrent and peer."""

from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import tempfile
from time import monotonic, sleep
import unittest

from song_helper import install, read_torrent, transfer

try:
    import libtorrent as lt
except ImportError:
    lt = None


@unittest.skipIf(lt is None, 'requires the packaged libtorrent version')
class TorrentTransferTest(unittest.TestCase):
    def test_generated_song(self):
        settings = {'listen_interfaces': '127.0.0.1:0', 'enable_dht': False,
                    'enable_lsd': False, 'enable_upnp': False, 'enable_natpmp': False,
                    'enable_ip_notifier': False}
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory).resolve()
            seed = base / 'seed'
            transfer_path = base / 'transfer'
            folder = base / 'songs'
            (seed / 'Fixture').mkdir(parents=True)
            transfer_path.mkdir()
            folder.mkdir()
            chart = b'#TITLE:Fixture\n#ARTIST:Synthetic\n#MP3:audio.ogg\nE\n'
            (seed / 'Fixture' / 'song.txt').write_bytes(chart)
            (seed / 'Fixture' / 'audio.ogg').write_bytes(b'audio' * 4096)

            storage = lt.file_storage()
            lt.add_files(storage, str(seed / 'Fixture'))
            metadata = lt.create_torrent(storage, 16 * 1024, flags=lt.create_torrent.v1_only)
            lt.set_piece_hashes(metadata, str(seed))
            torrent_file = base / 'fixture.torrent'
            torrent_file.write_bytes(lt.bencode(metadata.generate()))

            source = lt.session(settings)
            source_params, _ = read_torrent(lt, torrent_file)
            source_params.save_path = str(seed)
            source_params.flags |= lt.torrent_flags.seed_mode
            source.add_torrent(source_params)
            deadline = monotonic() + 15
            while not source.listen_port() and monotonic() < deadline:
                sleep(.02)
            self.assertGreater(source.listen_port(), 0)

            def stop():
                if monotonic() >= deadline:
                    self.fail('The local torrent did not finish')

            target_params, paths = read_torrent(lt, torrent_file)
            target = lt.session(settings)
            with redirect_stdout(StringIO()) as output:
                transfer(lt, target_params, transfer_path, stop, 'Fixture',
                         session=target, connect_peer=('127.0.0.1', source.listen_port()))
            self.assertIn('downloading', output.getvalue())
            install(transfer_path, folder, 'Fixture', paths, stop)
            self.assertEqual((folder / 'Fixture' / 'song.txt').read_bytes(), chart)


if __name__ == '__main__':
    unittest.main()
