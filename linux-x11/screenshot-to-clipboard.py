#!/usr/bin/env python3
"""Capture the screen (or the focused window with --window) on X11.

Saves the PNG to ~/Screenshots and puts the image on the clipboard.
Replaces gnome-screenshot for the Cinnamon Print and Alt+Print keys:
gnome-screenshot is single-instance and takes about 0.5 s, so a key pressed
during a capture was ignored. Each run here is its own process and takes
about 60 ms. linux-clipboard-saver.py skips the clipboard copy because
the identical file was just written. The process stays alive, serving the
image, until another program takes the clipboard.
"""

from __future__ import annotations

import sys
from datetime import datetime
from pathlib import Path

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gtk  # noqa: E402

sys.path.insert(0, str(Path(__file__).resolve().parent))
from clipboard_storage import write_new  # noqa: E402

SAVE_DIR = Path.home() / "Screenshots"


def capture_rect(window_only: bool) -> tuple[int, int, int, int]:
    root = Gdk.get_default_root_window()
    width, height = root.get_width(), root.get_height()
    active = Gdk.Screen.get_default().get_active_window() if window_only else None
    if active is None:
        return 0, 0, width, height
    frame = active.get_frame_extents()  # includes title bar and borders
    left, top = max(frame.x, 0), max(frame.y, 0)
    right, bottom = min(frame.x + frame.width, width), min(frame.y + frame.height, height)
    if right <= left or bottom <= top:
        return 0, 0, width, height
    return left, top, right - left, bottom - top


def main() -> int:
    captured = datetime.now()
    ok, _ = Gtk.init_check(sys.argv)
    if not ok:
        print("Unable to initialize GTK; is DISPLAY available?", file=sys.stderr)
        return 1
    pixbuf = Gdk.pixbuf_get_from_window(Gdk.get_default_root_window(),
                                        *capture_rect("--window" in sys.argv[1:]))
    success, data = pixbuf.save_to_bufferv("png", [], [])
    if not success:
        print("failed to encode screenshot as PNG", file=sys.stderr)
        return 1
    SAVE_DIR.mkdir(parents=True, exist_ok=True)
    print(write_new(SAVE_DIR, captured.strftime("%Y%m%d%H%M%S"), ".png", bytes(data)))

    # X11 clipboard content lives in its owner process, so serve the image
    # until another program takes the clipboard, then exit. (Handing it to
    # csd-clipboard with Gtk.Clipboard.store() left the clipboard empty.)
    clipboard = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)

    def owner_changed(_clipboard, event) -> None:
        # Our own selection window is a TEMP window; any other owner is FOREIGN.
        if event.owner is None or event.owner.get_window_type() == Gdk.WindowType.FOREIGN:
            Gtk.main_quit()

    clipboard.set_image(pixbuf)
    clipboard.connect("owner-change", owner_changed)
    Gtk.main()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
