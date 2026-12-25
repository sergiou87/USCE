import errno
from pathlib import Path
import tempfile
import unittest

from song_helper import JobCancelled, JobFailed, install, rename_exclusive, safe_path


class SongHelperTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.source = self.root / 'source'
        self.library = self.root / 'library'
        self.paths = [Path('Demo/chart.txt'), Path('Demo/audio.ogg'), Path('Demo/ignore.exe')]
        self.library.mkdir()
        for path in self.paths:
            item = self.source / path
            item.parent.mkdir(parents=True, exist_ok=True)
            item.write_bytes(b'fixture')

    def test_publish_only_song_files(self):
        install(self.source, self.library, 'Demo', self.paths, lambda: None)
        self.assertEqual((self.library / 'Demo/chart.txt').read_bytes(), b'fixture')
        self.assertTrue((self.library / 'Demo/audio.ogg').is_file())
        self.assertFalse((self.library / 'Demo/ignore.exe').exists())
        self.assertEqual(list((self.library / '.ultrastar-staging').iterdir()), [])

    def test_cancel_before_publish(self):
        calls = 0

        def stop():
            nonlocal calls
            calls += 1
            if calls == len(self.paths) + 1:
                raise JobCancelled

        with self.assertRaises(JobCancelled):
            install(self.source, self.library, 'Demo', self.paths, stop)
        self.assertFalse((self.library / 'Demo').exists())
        self.assertEqual(list((self.library / '.ultrastar-staging').iterdir()), [])

    def test_exclusive_rename_preserves_existing_directory(self):
        existing = self.library / 'existing'
        existing.mkdir()
        with self.assertRaises(OSError) as failure:
            rename_exclusive(self.source / 'Demo', existing)
        self.assertEqual(failure.exception.errno, errno.EEXIST)
        self.assertEqual(list(existing.iterdir()), [])
        self.assertTrue((self.source / 'Demo/chart.txt').exists())

    def test_reject_unsafe_metadata_paths(self):
        for path in ('../Song.txt', '/Song.txt', 'C:/Song.txt', 'Song/NUL.mp3',
                     'Song/.ultrastar-trash/chart.txt', 'Song/./chart.txt', 'Song /chart.txt'):
            with self.subTest(path=path), self.assertRaises(JobFailed):
                safe_path(path)


if __name__ == '__main__':
    unittest.main()
