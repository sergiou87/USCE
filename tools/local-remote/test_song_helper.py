import errno
from pathlib import Path
import tempfile
import unittest

from song_helper import JobCancelled, JobFailed, MEDIA, install, private_directory, rename_exclusive, safe_path
from song_trash import move_to_trash, revision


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

    def test_trash_keeps_media_referenced_by_another_root(self):
        folder = self.library / 'Demo'
        folder.mkdir()
        chart = folder / 'chart.txt'
        chart.write_text('#TITLE:Demo\n#MP3:shared.ogg\n#COVER:cover.jpg\n', encoding='utf-8')
        (folder / 'shared.ogg').write_bytes(b'audio')
        (folder / 'cover.jpg').write_bytes(b'cover')
        (folder / 'unrelated.png').write_bytes(b'other')
        other_root = self.root / 'second-library'
        other_root.mkdir()
        other = other_root / 'other.txt'
        other.write_text('#TITLE:Other\n#AUDIO:../library/Demo/shared.ogg\n', encoding='utf-8')
        approved = revision(chart)
        move_to_trash(chart, approved, [self.library, other_root], MEDIA - {'.txt'},
                      private_directory, rename_exclusive, lambda: None)
        self.assertFalse(chart.exists())
        self.assertTrue((folder / 'shared.ogg').exists())
        self.assertTrue((folder / 'unrelated.png').exists())
        self.assertFalse((folder / 'cover.jpg').exists())
        trash = next((self.library / '.ultrastar-trash').iterdir())
        self.assertEqual(revision(trash / 'Demo' / 'chart.txt'), approved)
        self.assertTrue((trash / 'Demo' / 'cover.jpg').exists())

    def test_trash_rejects_changed_chart(self):
        chart = self.library / 'chart.txt'
        chart.write_bytes(b'initial')
        approved = revision(chart)
        chart.write_bytes(b'changed')
        with self.assertRaisesRegex(ValueError, 'chart changed'):
            move_to_trash(chart, approved, [self.library], MEDIA - {'.txt'},
                          private_directory, rename_exclusive, lambda: None)
        self.assertEqual(chart.read_bytes(), b'changed')


if __name__ == '__main__':
    unittest.main()
