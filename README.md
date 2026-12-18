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
  `archives/YYYY-MM-DD-images` and `archives/YYYY-MM-DD-txt` at startup and
  midnight without overwriting (and any legacy top-level `YYYY-MM-DD-*` folders
  are automatically moved into `archives/`), keeping the root directory focused
  on today's captures.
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
(`linux-clipboard-saver.service`, paired with an XDG autostart entry in
`~/.config/autostart/linux-clipboard-saver.desktop` so X11 desktops that do not
activate `graphical-session.target` start it automatically on login without
crash-looping on headless or lingering boots). For real X11 sessions
(Mint/Cinnamon, XFCE, etc. — GTK `owner-change` does not fire under GNOME
Wayland).

```sh
bash linux-x11/install-clipboard-saver.sh
```

Logs go to the user journal (`journalctl --user -u linux-clipboard-saver`).

Run the daily archive pass manually:

```sh
/usr/bin/python3 linux-x11/clipboard_storage.py --dry-run
/usr/bin/python3 linux-x11/clipboard_storage.py
```

**Optional companion — fast X11 screenshot to clipboard:**
`screenshot-to-clipboard.py` captures the screen (or `--window`), writes the
PNG to `~/Screenshots`, and serves it on the clipboard without single-instance
delays (`linux-clipboard-saver.py` deduplicates the write). Bind `Print` and
`Alt+Print` on Cinnamon:

```sh
bash linux-x11/install-cinnamon-screenshot-keys.sh
```

### Windows (`windows/`)

PowerShell watcher (`windows/SaveClipboardWatcher.ps1` +
`windows/ClipboardStorage.ps1`) using Win32 `AddClipboardFormatListener` via an
inline C# hidden message-only window, kept alive by a Scheduled Task
(`SaveClipboardWatcher`). Daily archiving runs in a separate child PowerShell
process so it never stalls capture.

```powershell
.\windows\install-clipboard-watcher.ps1
```

Creates the user-level task if absent, or repoints an existing user-level task
to this repo and restarts it. Run from an elevated PowerShell (or pass
`-Rebuild`) to replace an older or admin-owned task with the canonical
always-running settings.

**Why dual triggers (instead of in-process retry or a watchdog):**
- **Logon trigger (30 s delay):** restarts after reboot once the desktop session is ready (early boot kills with `0xC000013A` terminate any in-process retry loop).
- **Periodic trigger (every 5 min for 9999 days):** recovers from crashes even after manual `Start-ScheduledTask` (logon-trigger repetition only arms on natural logon; `[TimeSpan]::MaxValue` is rejected by Task Scheduler).
- **`MultipleInstances=IgnoreNew`:** repeat ticks leave a running watcher untouched.
- **`conhost.exe --headless`:** prevents Windows Terminal from flashing a window every 5 minutes.

**Observe, verify, or restart:**

```powershell
# Live-tail activity log (text clips log character counts only, never text/filenames)
Get-Content C:\Screenshots\watcher.log -Wait

# Check running process and task state (fresh launch spends ~2s compiling inline C#)
Get-CimInstance Win32_Process |
  Where-Object { $_.CommandLine -match '-File.*SaveClipboardWatcher\.ps1' } |
  Select-Object ProcessId, CreationDate
Get-ScheduledTask -TaskName SaveClipboardWatcher | Select-Object TaskName, State

# Restart
Get-CimInstance Win32_Process |
  Where-Object { $_.CommandLine -match '-File.*SaveClipboardWatcher\.ps1' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-ScheduledTask -TaskName SaveClipboardWatcher
```

*Known limitation:* images are read from the `Bitmap` clipboard format (covers
Snipping Tool, `PrtScn`, and most app copies). Sources exposing an image only as
PNG/DIB may be missed unless `Clipboard::GetImage()` is also checked.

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
