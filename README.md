# autosave-clipboard-images

Always-on, event-driven clipboard savers (images and text) for **GNOME Wayland**,
**Linux X11** (Mint/Cinnamon and other GTK desktops), and **Windows**, plus
zero-overlay screenshot-to-clipboard helpers.

## Design principles

- **Event-driven, never polling:** Each platform subscribes to its native
  clipboard-change notification (`MetaSelection::owner-changed` inside GNOME
  Shell, GTK `owner-change` on X11, Win32 `AddClipboardFormatListener` on
  Windows). Zero idle CPU and no UI/context-menu interference.
- **Never modifies the clipboard:** Saving is read-only; copied images and text
  remain pasteable.
- **Daily archive folders:** Today's captures stay in `~/Screenshots` (Linux)
  or `C:\Screenshots` (Windows). Completed days automatically move into
  `YYYY-MM-DD-images` and `YYYY-MM-DD-txt` at startup and midnight without
  overwriting.
- **Skips secrets and short clips:** Password-manager hints, clips of 18
  characters or fewer, API keys/tokens/private keys, and password-shaped single
  words are skipped across all three platforms using one shared test suite.

See [SPEC.md](SPEC.md) for the full storage contract, secret-filtering rules,
and move safety guarantees.

## Platforms

### GNOME Wayland (`gnome/`)

Wayland isolates clipboard reads from background apps, and Mutter does not
expose the `wlr-data-control` protocol, so the saver runs as a GNOME Shell
extension (`clipboard-image-saver@ernop`, GNOME Shell 50).

```sh
bash gnome/install-clipboard-saver.sh
```

GNOME caches extension JavaScript until the next login; updates take effect on
re-login while the current session keeps running.

Run the daily archive pass manually without restarting Shell:

```sh
gjs -m gnome/clipboard-saver/archive.js --dry-run
gjs -m gnome/clipboard-saver/archive.js
```

**Optional companion — instant screenshot to clipboard (`snip-clipboard@ef`):**
`Print` copies the whole screen, `Alt+Print` copies the focused window, and
`Shift+Print` drags a region straight to the clipboard (no overlay, flash,
sound, or duplicate file; the clipboard saver archives the PNG):

```sh
bash gnome/install-snip-clipboard.sh
```

### Linux X11 (`linux-x11/`)

GTK 3 Python daemon managed as a systemd user service
(`linux-clipboard-saver.service`). For real X11 sessions (Mint/Cinnamon, XFCE,
etc. — GTK `owner-change` does not fire under GNOME Wayland).

```sh
bash linux-x11/install-clipboard-saver.sh
```

Logs go to `~/.local/state/autosave-clipboard-images/linux-clipboard-saver.log`.

**Optional companion — fast X11 screenshot to clipboard:**
`screenshot-to-clipboard.py` captures the screen (or `--window`), writes the
PNG to `~/Screenshots`, and serves it on the clipboard without single-instance
delays (`linux-clipboard-saver.py` deduplicates the write). Bind `Print` and
`Alt+Print` on Cinnamon:

```sh
bash linux-x11/install-cinnamon-screenshot-keys.sh
```

### Windows (`windows/`)

PowerShell watcher using Win32 `AddClipboardFormatListener` via an inline C#
hidden message-only window, kept alive by a Windows Scheduled Task
(`SaveClipboardWatcher`) with dual triggers (logon + 5-minute periodic
re-trigger). See [windows/README.md](windows/README.md) and
[windows/RELIABILITY.md](windows/RELIABILITY.md).

```powershell
.\windows\install-clipboard-watcher.ps1
```

If an existing task was created elevated and refuses modification, rebuild it
once from an elevated PowerShell:

```powershell
.\windows\fix-clipboard-watcher-task.ps1
```

## Tests

All three platforms share `tests/cases.json` (18 archive-date cases) and
`tests/secret-cases.json` (51 secret-filtering cases), plus platform capture,
move-safety, and concurrency tests.

Run all five test suites on Linux (requires `gjs`, `node`, `python3` with
PyGObject/GIO, and `pwsh`):

```sh
bash tests/run-all.sh
```

Or individually:

```sh
gjs -m tests/test-storage.js
node tests/test-capture.cjs
/usr/bin/python3 tests/test_storage.py
/usr/bin/python3 tests/test_x11_capture.py
pwsh -NoProfile -File tests/test-storage.ps1
```
