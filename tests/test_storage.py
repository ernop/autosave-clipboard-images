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
        self.assertEqual(archive_folder('20250515123456-2.png', modified, now), '2025-05-15-images')
        self.assertEqual(archive_folder('Words_20250515123456-3.txt', modified, now), '2025-05-15-txt')

    def test_moves_and_resume(self):
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as outside:
            root = Path(tmp)
            old = root / '20250515123456.png'
            old.write_bytes(b'original')
            os.utime(old, (1750000000, 1750000000))
            before = old.stat()
            current = root / '20260923123456.txt'
            current.write_text('current')
            target = root / '2025-05-15-images'
            target.mkdir()
            collision = root / '20250515123457.png'
            collision.write_bytes(b'source')
            (target / collision.name).write_bytes(b'destination')
            (root / '2025-04-01-images').symlink_to(outside)
            blocked = root / '20250401000000.png'
            blocked.write_bytes(b'blocked')
            (root / '20250101000000.png').symlink_to(old)
            result = archive_completed_days(root, datetime(2026, 9, 23))
            self.assertEqual((result['moved'], len(result['errors'])), (1, 2))
            moved = target / old.name
            self.assertEqual(moved.read_bytes(), b'original')
            after = moved.stat()
            self.assertEqual((after.st_ino, after.st_dev, after.st_size, after.st_mtime_ns),
                             (before.st_ino, before.st_dev, before.st_size, before.st_mtime_ns))
            self.assertEqual(collision.read_bytes(), b'source')
            self.assertEqual((target / collision.name).read_bytes(), b'destination')
            self.assertTrue(current.exists())
            self.assertTrue(blocked.exists())
            self.assertEqual(archive_completed_days(root, datetime(2026, 9, 23))['moved'], 0)
            (target / collision.name).unlink()
            self.assertEqual(archive_completed_days(root, datetime(2026, 9, 23))['moved'], 1)
            self.assertEqual(archive_completed_days(root, datetime(2026, 9, 24))['moved'], 1)


if __name__ == '__main__':
    unittest.main()
