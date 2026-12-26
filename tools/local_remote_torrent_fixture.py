"""Generate one song and seed it to the packaged helper without public peers."""

from contextlib import contextmanager
from pathlib import Path
import socket
import socketserver
import struct
import threading
import wave


TITLE = 'Local Remote torrent fixture'


@contextmanager
def song_torrent(root):
    import libtorrent as lt

    folder = root / 'seed' / 'LocalRemoteFixture'
    folder.mkdir(parents=True)
    (folder / 'chart.txt').write_text(
        f'#TITLE:{TITLE}\n#ARTIST:USCE\n#MP3:audio.wav\n#BPM:120\n#GAP:0\n: 0 8 12 Test\nE\n',
        encoding='utf-8',
    )
    with wave.open(str(folder / 'audio.wav'), 'wb') as audio:
        audio.setparams((1, 2, 44100, 0, 'NONE', 'not compressed'))
        audio.writeframes(b'\0\0' * 44100)

    seed = lt.session({'listen_interfaces': '127.0.0.1:0', 'enable_dht': False,
                       'enable_lsd': False, 'enable_upnp': False, 'enable_natpmp': False})

    class Tracker(socketserver.BaseRequestHandler):
        def handle(self):
            packet, server = self.request
            if len(packet) < 16:
                return
            action, transaction = struct.unpack_from('!II', packet, 8)
            if action == 0:
                reply = struct.pack('!IIQ', 0, transaction, 1)
            elif action == 1 and len(packet) >= 98:
                reply = (struct.pack('!IIIII', 1, transaction, 1, 0, 1)
                         + socket.inet_aton('127.0.0.1') + struct.pack('!H', seed.listen_port()))
            else:
                return
            server.sendto(reply, self.client_address)

    with socketserver.UDPServer(('127.0.0.1', 0), Tracker) as tracker:
        files = lt.file_storage()
        lt.add_files(files, str(folder))
        metadata = lt.create_torrent(files, 16384, flags=lt.create_torrent.v1_only)
        metadata.set_priv(True)
        lt.set_piece_hashes(metadata, str(folder.parent))
        params = lt.load_torrent_buffer(lt.bencode(metadata.generate()))
        params.save_path = str(folder.parent)
        params.flags |= lt.torrent_flags.seed_mode
        handle = seed.add_torrent(params)
        metadata.add_tracker(f'udp://127.0.0.1:{tracker.server_address[1]}/announce')
        torrent = root / 'fixture.torrent'
        torrent.write_bytes(lt.bencode(metadata.generate()))
        worker = threading.Thread(target=tracker.serve_forever, daemon=True)
        worker.start()
        try:
            yield torrent, folder
        finally:
            tracker.shutdown()
            worker.join()
            seed.remove_torrent(handle)
