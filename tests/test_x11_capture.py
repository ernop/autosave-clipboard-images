"""Exercise X11 capture callbacks without touching the desktop clipboard."""
import contextlib
import importlib.util
import io
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

linux_dir = Path(__file__).resolve().parents[1] / 'linux-x11'
sys.path.insert(0, str(linux_dir))
spec = importlib.util.spec_from_file_location('x11_saver', linux_dir / 'linux-clipboard-saver.py')
saver = importlib.util.module_from_spec(spec)
spec.loader.exec_module(saver)

# Clips of 18 characters or fewer are not saved.
NOTE = 'A 雪 fell on the roof today'
SECOND = 'B is the second note today'


class Atom:
    def __init__(self, name):
        self._name = name

    def name(self):
        return self._name


class Clipboard:
    def __init__(self):
        self.text = NOTE
        self.image = None
        self.targets = ['UTF8_STRING', 'text/plain;charset=utf-8']
        self.restored = []
        self.reads = 0

    def connect(self, signal, callback):
        self.callback = callback

    def wait_for_targets(self):
        return True, [Atom(name) for name in self.targets]

    def wait_for_text(self):
        self.reads += 1
        return self.text

    def wait_for_image(self):
        return self.image

    def set_text(self, text, length):
        self.restored.append(text)
        self.text, self.image = text, None

    def store(self):
        pass

    def copy(self, text, image=None):
        self.text, self.image = text, image
        self.callback()


class CaptureTests(unittest.TestCase):
    def run_capture(self, root, clipboard, events):
        gtk = SimpleNamespace(init_check=lambda args: (True, []),
                              Clipboard=SimpleNamespace(get=lambda selection: clipboard), main=events)
        glib = SimpleNamespace(timeout_add_seconds=lambda *args: None)
        printed = io.StringIO()
        with patch.object(saver, 'SAVE_DIR', root), patch.object(saver, 'Gtk', gtk), \
                patch.object(saver, 'GLib', glib), \
                patch.object(saver, 'pixbuf_png_bytes', return_value=b'png bytes'), \
                contextlib.redirect_stdout(printed), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(saver.main(), 0)
        return printed.getvalue()

    def test_short_clips_keys_and_passwords_are_not_saved_or_printed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clipboard = Clipboard()
            def events():
                clipboard.copy('see you at 5, ok?')
                clipboard.copy('  Hunter2!Secret\n')
                clipboard.copy('aws_access_key_id = AKIAABCDEFGHIJKLMNOP')
                clipboard.targets.append('x-kde-passwordManagerHint')
                reads = clipboard.reads
                clipboard.copy('plain words a password manager copied')
                self.assertEqual(clipboard.reads, reads, 'a clip a password manager marked is not even read')
            printed = self.run_capture(root, clipboard, events)
            self.assertEqual([p.read_text() for p in root.glob('*.txt')], [NOTE])
            self.assertIn('saved text: 26 characters', printed)
            self.assertEqual(printed.count('skipped a short or secret-looking clip'), 3)
            self.assertIn('skipped a clip a password manager marked secret', printed)
            for text in ('fell', 'see you', 'Hunter2', 'AKIA', 'plain'):
                self.assertNotIn(text, printed)

    def test_image_offered_with_skipped_text_is_saved(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clipboard = Clipboard()
            printed = self.run_capture(root, clipboard, lambda: clipboard.copy('42', object()))
            self.assertEqual([p.read_text() for p in root.glob('*.txt')], [NOTE])
            self.assertEqual(len(list(root.glob('*.png'))), 1)
            self.assertIn('skipped a short or secret-looking clip', printed)

    def test_image_remains_pasteable_after_text_and_duplicate_image(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clipboard = Clipboard()
            image = object()
            def events():
                clipboard.copy(SECOND)
                clipboard.copy(NOTE)
                clipboard.copy(None, image)
                clipboard.copy(None, image)
            self.run_capture(root, clipboard, events)
            self.assertEqual(clipboard.restored, [])
            self.assertIs(clipboard.image, image)
            self.assertIsNone(clipboard.text)
            self.assertEqual(sorted(p.read_text() for p in root.glob('*.txt')), [NOTE, SECOND])
            self.assertEqual(len(list(root.glob('*.png'))), 1)

    def test_same_second_captures_get_distinct_files(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(saver, 'SAVE_DIR', Path(tmp)):
            captured = saver.datetime(2026, 10, 2, 11, 1, 58)
            for data in (b'full screen', b'window', b'area'):
                saver.save_image(data, captured)
            saver.save_text('B', captured)
            saver.save_text('B', captured)
            self.assertEqual({p.name: p.read_bytes() for p in Path(tmp).iterdir()},
                             {'20261002110158.png': b'full screen', '20261002110158-2.png': b'window',
                              '20261002110158-3.png': b'area', 'B_20261002110158.txt': b'B',
                              'B_20261002110158-2.txt': b'B'})

    def test_image_already_written_by_screenshot_script_is_not_saved_twice(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Today's name: the startup archive pass moves earlier days out of the root.
            name = saver.datetime.now().strftime('%Y%m%d%H%M%S') + '.png'
            (root / name).write_bytes(b'png bytes')
            clipboard = Clipboard()
            clipboard.text = None
            self.run_capture(root, clipboard, lambda: clipboard.copy(None, object()))
            self.assertEqual([p.name for p in root.glob('*.png')], [name])

    def test_failed_save_can_be_retried(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clipboard = Clipboard()
            original = saver.save_text
            attempts = []
            def save(text, captured):
                attempts.append(text)
                if len(attempts) == 1:
                    raise OSError('synthetic disk error')
                return original(text, captured)
            with patch.object(saver, 'save_text', side_effect=save):
                self.run_capture(root, clipboard, lambda: clipboard.copy(NOTE))
            self.assertEqual(attempts, [NOTE, NOTE])
            self.assertEqual([p.read_text() for p in root.glob('*.txt')], [NOTE])

    def test_missing_display_exits_with_no_display_code(self):
        gtk = SimpleNamespace(init_check=lambda args: (False, []))
        err = io.StringIO()
        with patch.object(saver, 'Gtk', gtk), contextlib.redirect_stderr(err):
            self.assertEqual(saver.main(), saver.EXIT_NO_DISPLAY)
        self.assertEqual(saver.EXIT_NO_DISPLAY, 78)
        self.assertIn('DISPLAY', err.getvalue())

    def test_installer_writes_bounded_unit_and_xdg_autostart(self):
        import os
        import subprocess

        installer = linux_dir / 'install-clipboard-saver.sh'
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            fake_bin = tmp_path / 'bin'
            fake_bin.mkdir()
            calls_log = tmp_path / 'systemctl.log'
            stub = fake_bin / 'systemctl'
            stub.write_text(
                f'#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "{calls_log}"\nexit 0\n',
                encoding='utf-8',
            )
            stub.chmod(0o755)
            env = {k: v for k, v in os.environ.items() if k not in ('DISPLAY', 'XAUTHORITY')}
            env['HOME'] = str(tmp_path)
            env['PATH'] = f"{fake_bin}:{env.get('PATH', '')}"

            proc = subprocess.run(['bash', str(installer)], env=env, capture_output=True, text=True, check=True)
            self.assertIn('No X11 DISPLAY is active right now', proc.stdout)

            unit = (tmp_path / '.config/systemd/user/linux-clipboard-saver.service').read_text(encoding='utf-8')
            self.assertIn('ConditionEnvironment=DISPLAY', unit)
            self.assertIn('StartLimitIntervalSec=300', unit)
            self.assertIn('StartLimitBurst=5', unit)
            self.assertIn('Restart=on-failure', unit)
            self.assertIn('RestartPreventExitStatus=78', unit)
            self.assertIn('WantedBy=graphical-session.target', unit)
            self.assertNotIn('WantedBy=default.target', unit)
            self.assertNotIn('StandardOutput=append:', unit)

            desktop = (tmp_path / '.config/autostart/linux-clipboard-saver.desktop').read_text(encoding='utf-8')
            self.assertIn('import-environment DISPLAY XAUTHORITY', desktop)
            self.assertIn('linux-clipboard-saver.service', desktop)

            calls = calls_log.read_text(encoding='utf-8').splitlines()
            self.assertIn('--user disable linux-clipboard-saver.service', calls)
            self.assertIn('--user enable linux-clipboard-saver.service', calls)
            self.assertIn('--user stop linux-clipboard-saver.service', calls)
            self.assertNotIn('--user restart linux-clipboard-saver.service', calls)

            # With DISPLAY present, installer imports DISPLAY/XAUTHORITY and restarts immediately.
            calls_log.unlink()
            env_x11 = {**env, 'DISPLAY': ':0'}
            proc2 = subprocess.run(['bash', str(installer)], env=env_x11, capture_output=True, text=True, check=True)
            self.assertIn('DISPLAY=:0', proc2.stdout)
            calls2 = calls_log.read_text(encoding='utf-8').splitlines()
            self.assertIn('--user import-environment DISPLAY XAUTHORITY', calls2)
            self.assertIn('--user restart linux-clipboard-saver.service', calls2)


if __name__ == '__main__':
    unittest.main()
