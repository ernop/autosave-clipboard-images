#!/usr/bin/env python3
"""Save Linux clipboard text and images to ~/Screenshots.

Text and images are deduplicated per session by hash. Saving never changes
the clipboard, so the copied content remains available to paste. Text of 18
characters or fewer, keys and passwords are not saved
(clipboard_storage.looks_secret).
"""

from __future__ import annotations

import hashlib
import re
import signal
import sys
from datetime import datetime, timedelta
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gtk, GLib  # noqa: E402

from clipboard_storage import PASSWORD_MANAGER_HINT, archive_completed_days, looks_secret, write_new


SAVE_DIR = Path.home() / "Screenshots"
# EX_CONFIG: paired with RestartPreventExitStatus=78 so systemd never crash-loops when headless.
EXIT_NO_DISPLAY = 78


def timestamp(captured: datetime) -> str:
    return captured.strftime("%Y%m%d%H%M%S")


def hash_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def text_prefix(text: str) -> str:
    alnum = re.sub(r"[^A-Za-z0-9]+", "", text)
    if alnum:
        return alnum[:20]

    slug = re.sub(r"[^A-Za-z0-9_-]+", "-", text.strip()).strip("-")
    return (slug or "clipboard-text")[:20]


def save_text(text: str, captured: datetime) -> Path:
    return write_new(SAVE_DIR, f"{text_prefix(text)}_{timestamp(captured)}", ".txt", text.encode("utf-8"))


def marked_secret(clipboard) -> bool:
    """True when a password manager copied the clip and marked it secret."""
    ok, targets = clipboard.wait_for_targets()
    return ok and any(target.name() == PASSWORD_MANAGER_HINT for target in targets or [])


def pixbuf_png_bytes(pixbuf) -> bytes:
    success, data = pixbuf.save_to_bufferv("png", [], [])
    if not success:
        raise RuntimeError("failed to encode clipboard image as PNG")
    return bytes(data)


def save_image(png_data: bytes, captured: datetime) -> Path:
    return write_new(SAVE_DIR, timestamp(captured), ".png", png_data)


def saved_recently(png_data: bytes, seconds: float = 10) -> bool:
    """True if screenshot-to-clipboard.py already wrote these exact bytes."""
    cutoff = datetime.now().timestamp() - seconds
    for path in SAVE_DIR.glob("*.png"):
        stat = path.stat()
        if stat.st_mtime >= cutoff and stat.st_size == len(png_data) and path.read_bytes() == png_data:
            return True
    return False


def main() -> int:
    ok, _ = Gtk.init_check(sys.argv)
    if not ok:
        print("Unable to initialize GTK; no usable X11 DISPLAY available.", file=sys.stderr)
        return EXIT_NO_DISPLAY

    SAVE_DIR.mkdir(parents=True, exist_ok=True)
    clipboard = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)

    seen_text_hashes: set[str] = set()
    seen_image_hashes: set[str] = set()
    state = {"archive_day": datetime.now().strftime("%Y-%m-%d")}
    archive_worker = ThreadPoolExecutor(max_workers=1)

    def archive() -> None:
        result = archive_completed_days(SAVE_DIR)
        print(f"daily archive: {result}", flush=True)
        if result['errors']:
            raise RuntimeError("\n".join(result['errors']))

    def archive_finished(future) -> None:
        try:
            future.result()
        except Exception as exc:
            print(f"daily archive failed: {exc}", file=sys.stderr, flush=True)
            GLib.idle_add(show_archive_error, str(exc))

    def show_archive_error(message: str) -> bool:
        dialog = Gtk.MessageDialog(message_type=Gtk.MessageType.ERROR,
                                   buttons=Gtk.ButtonsType.CLOSE,
                                   text="Clipboard daily archive incomplete")
        dialog.format_secondary_text(message)
        dialog.connect("response", lambda widget, _response: widget.destroy())
        dialog.show()
        return GLib.SOURCE_REMOVE

    def request_archive() -> None:
        archive_worker.submit(archive).add_done_callback(archive_finished)

    def check_day() -> None:
        day = datetime.now().strftime("%Y-%m-%d")
        if state["archive_day"] != day:
            state["archive_day"] = day
            request_archive()

    def arm_day_timer() -> None:
        now = datetime.now()
        upcoming = datetime.combine(now.date() + timedelta(days=1), datetime.min.time())
        seconds = max(1, int(upcoming.timestamp() - now.timestamp()) + 1)
        GLib.timeout_add_seconds(seconds, day_elapsed)

    def day_elapsed() -> bool:
        check_day()
        arm_day_timer()
        return GLib.SOURCE_REMOVE

    request_archive()
    arm_day_timer()

    print(f"Linux clipboard saver started. Saving to {SAVE_DIR}", flush=True)

    def handle_clipboard_change() -> None:
        captured = datetime.now()
        check_day()
        try:
            if marked_secret(clipboard):
                print("skipped a clip a password manager marked secret", flush=True)
                return
            text = clipboard.wait_for_text()
            if text and not looks_secret(text):
                text_hash = hash_bytes(text.encode("utf-8"))
                if text_hash not in seen_text_hashes:
                    save_text(text, captured)
                    seen_text_hashes.add(text_hash)
                    # A text clip's name starts with its text, and the journal keeps what is printed.
                    print(f"saved text: {len(text)} characters", flush=True)
            else:
                if text:
                    # An image offered with the skipped text is still saved.
                    print("skipped a short or secret-looking clip", flush=True)
                image = clipboard.wait_for_image()
                if image is not None:
                    png_data = pixbuf_png_bytes(image)
                    image_hash = hash_bytes(png_data)
                    if image_hash not in seen_image_hashes:
                        if not saved_recently(png_data):
                            path = save_image(png_data, captured)
                            print(f"saved image: {path}", flush=True)
                        seen_image_hashes.add(image_hash)
            if captured.date() < datetime.now().date():
                request_archive()
        except Exception as exc:
            print(f"clipboard saver error: {exc}", file=sys.stderr, flush=True)

    def on_owner_change(*_args) -> None:
        handle_clipboard_change()

    clipboard.connect("owner-change", on_owner_change)
    handle_clipboard_change()

    if hasattr(GLib, "unix_signal_add"):
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, lambda: (Gtk.main_quit(), GLib.SOURCE_REMOVE)[1])

    try:
        Gtk.main()
    except KeyboardInterrupt:
        return 0
    finally:
        archive_worker.shutdown(wait=True)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
