import json
import os
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'linux-x11'))
from clipboard_storage import archive_folder, archive_completed_days, looks_secret


class StorageTests(unittest.TestCase):
    def test_shared_secret_cases(self):
        for item in json.loads(Path(__file__).with_name('secret-cases.json').read_text(encoding='utf-8')):
            text = ''.join(item['parts']) if 'parts' in item else item['text']
            with self.subTest(item['why']):
                self.assertEqual(looks_secret(text), item['secret'])

    def test_shared_policy(self):
        for item in json.loads(Path(__file__).with_name('cases.json').read_text()):
            with self.subTest(name=item['name']):
                args = (item['name'], datetime.fromisoformat(item['modified']), datetime.fromisoformat(item['now']))
                if item.get('error'):
                    with self.assertRaises(ValueError):
                        archive_folder(*args)
                else:
                    self.assertEqual(archive_folder(*args), item['folder'])

    def test_same_second_suffix_keeps_filename_date(self):
        # The X11 saver appends -2, -3, ... to captures in an already-used second.
        now, modified = datetime(2026, 9, 23), datetime(2026, 9, 1)
        self.assertEqual(archive_folder('20250515123456-2.png', modified, now), 'archives/2025-05-15-images')
        self.assertEqual(archive_folder('Words_20250515123456-3.txt', modified, now), 'archives/2025-05-15-txt')

    def test_moves_and_resume(self):
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as outside:
            root = Path(tmp)
            archives = root / 'archives'
            archives.mkdir()
            old = root / '20250515123456.png'
            old.write_bytes(b'original')
            os.utime(old, (1750000000, 1750000000))
            before = old.stat()
            current = root / '20260923123456.txt'
            current.write_text('current')
            target = archives / '2025-05-15-images'
            target.mkdir()
            collision = root / '20250515123457.png'
            collision.write_bytes(b'source')
            (target / collision.name).write_bytes(b'destination')

            legacy_dir = root / '2025-05-14-images'
            legacy_dir.mkdir()
            legacy_file = legacy_dir / '20250514111111.png'
            legacy_file.write_bytes(b'legacy')
            legacy_before = legacy_file.stat()

            merge_src = root / '2025-05-15-txt'
            merge_src.mkdir()
            (merge_src / 'unique_20250515100000.txt').write_text('unique')
            (merge_src / 'clash_20250515100001.txt').write_text('merge source')
            merge_dst = archives / '2025-05-15-txt'
            merge_dst.mkdir()
            (merge_dst / 'clash_20250515100001.txt').write_text('merge dest')

            (root / '2026-09-23-txt').mkdir()
            (root / '2026-10-01-images').mkdir()
            (root / 'notes').mkdir()
            (root / '2025-02-30-images').mkdir()

            (archives / '2025-04-01-images').symlink_to(outside)
            (root / '2025-04-03-images').symlink_to(outside)
            blocked = root / '20250401000000.png'
            blocked.write_bytes(b'blocked')
            (root / '20250101000000.png').symlink_to(old)

            result = archive_completed_days(root, datetime(2026, 9, 23))
            self.assertEqual((result['moved'], result['movedFolders'], len(result['errors'])), (2, 1, 4))
            moved = target / old.name
            self.assertEqual(moved.read_bytes(), b'original')
            after = moved.stat()
            self.assertEqual((after.st_ino, after.st_dev, after.st_size, after.st_mtime_ns),
                             (before.st_ino, before.st_dev, before.st_size, before.st_mtime_ns))
            moved_legacy = archives / '2025-05-14-images' / '20250514111111.png'
            self.assertFalse(legacy_dir.exists())
            self.assertEqual(moved_legacy.read_bytes(), b'legacy')
            legacy_after = moved_legacy.stat()
            self.assertEqual((legacy_after.st_ino, legacy_after.st_dev, legacy_after.st_size, legacy_after.st_mtime_ns),
                             (legacy_before.st_ino, legacy_before.st_dev, legacy_before.st_size, legacy_before.st_mtime_ns))
            self.assertEqual((merge_dst / 'unique_20250515100000.txt').read_text(), 'unique')
            self.assertEqual((merge_src / 'clash_20250515100001.txt').read_text(), 'merge source')
            self.assertEqual((merge_dst / 'clash_20250515100001.txt').read_text(), 'merge dest')
            self.assertEqual(collision.read_bytes(), b'source')
            self.assertEqual((target / collision.name).read_bytes(), b'destination')
            self.assertTrue(current.exists())
            self.assertTrue(blocked.exists())
            self.assertTrue((root / '2026-09-23-txt').is_dir())
            self.assertTrue((root / '2026-10-01-images').is_dir())
            self.assertTrue((root / 'notes').is_dir())
            self.assertTrue((root / '2025-02-30-images').is_dir())
            self.assertTrue((root / '2025-04-03-images').is_symlink())

            rerun = archive_completed_days(root, datetime(2026, 9, 23))
            self.assertEqual((rerun['moved'], rerun['movedFolders']), (0, 0))

            (target / collision.name).unlink()
            (merge_dst / 'clash_20250515100001.txt').unlink()
            resumed = archive_completed_days(root, datetime(2026, 9, 23))
            self.assertEqual((resumed['moved'], resumed['movedFolders'], len(resumed['errors'])), (2, 1, 2))
            self.assertFalse(merge_src.exists())

            rollover = archive_completed_days(root, datetime(2026, 9, 24))
            self.assertEqual((rollover['moved'], rollover['movedFolders']), (1, 1))
            self.assertTrue((archives / '2026-09-23-txt' / current.name).exists())

    def test_symlink_archives_and_dry_run(self):
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as outside:
            root = Path(tmp)
            (root / 'archives').symlink_to(outside)
            (root / '20250501000000.png').write_bytes(b'stay')
            (root / '2025-05-02-images').mkdir()
            result = archive_completed_days(root, datetime(2026, 9, 23))
            self.assertEqual((result['moved'], result['movedFolders'], len(result['errors'])), (0, 0, 2))
            self.assertTrue((root / '20250501000000.png').exists())
            self.assertTrue((root / '2025-05-02-images').is_dir())

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / '20250501000000.png').write_bytes(b'dry')
            (root / '2025-05-02-images').mkdir()
            result = archive_completed_days(root, datetime(2026, 9, 23), dry_run=True)
            self.assertEqual((result['moved'], result['movedFolders'], result['errors']), (1, 1, []))
            self.assertFalse((root / 'archives').exists())

    def test_merge_keeps_unexpected_subdirectory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / '2025-05-15-images'
            src.mkdir()
            (src / 'nested').mkdir()
            (src / '20250515000000.png').write_bytes(b'ok')
            dst = root / 'archives' / '2025-05-15-images'
            dst.mkdir(parents=True)
            result = archive_completed_days(root, datetime(2026, 9, 23))
            self.assertEqual((result['moved'], result['movedFolders'], len(result['errors'])), (1, 0, 1))
            self.assertTrue((dst / '20250515000000.png').exists())
            self.assertTrue((src / 'nested').is_dir())


if __name__ == '__main__':
    unittest.main()
