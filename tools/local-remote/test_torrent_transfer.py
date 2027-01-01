"""Verify a real transfer using only a generated loopback torrent and peer."""

from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import tempfile
from time import monotonic, sleep
import unittest

from song_helper import PUBLIC_TRACKERS, add_public_trackers, install, read_torrent, transfer

try:
    import libtorrent as lt
except ImportError:
    lt = None


@unittest.skipIf(lt is None, 'requires the packaged libtorrent version')
class TorrentTransferTest(unittest.TestCase):
    def test_public_tracker_fallback_preserves_original_and_private_trackers(self):
        original = 'https://tracker.example.invalid/announce'
        session = lt.session({'listen_interfaces': '127.0.0.1:0', 'enable_dht': False,
                              'enable_lsd': False, 'enable_upnp': False, 'enable_natpmp': False,
                              'enable_ip_notifier': False})
        for private in (False, True):
            with self.subTest(private=private), tempfile.TemporaryDirectory() as directory:
                trackers = [original] if private else [original, PUBLIC_TRACKERS[0]]
                params = lt.load_torrent_buffer(lt.bencode({
                    'announce': original.encode(), 'announce-list': [[url.encode()] for url in trackers],
                    'info': {'name': b'Fixture', 'length': 1, 'piece length': 16384,
                             'pieces': bytes(20), 'private': int(private)},
                }))
                before = {url: tier for tier, url in enumerate(trackers)}
                add_public_trackers(params)
                params.save_path = directory
                params.flags = (params.flags | lt.torrent_flags.paused) & ~lt.torrent_flags.auto_managed
                handle = session.add_torrent(params)
                actual = {entry['url']: entry['tier'] for entry in handle.trackers()}
                self.assertEqual({url: actual[url] for url in before}, before)
                if private:
                    self.assertEqual(actual, before)
                else:
                    self.assertEqual(set(actual), {original, *PUBLIC_TRACKERS})
                    self.assertGreater(actual[PUBLIC_TRACKERS[-1]], max(before.values()))
                session.remove_torrent(handle)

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
