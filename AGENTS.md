# AGENTS.md — autosave-clipboard-images

Cross-platform, event-driven clipboard savers (images and text) and
screenshot-to-clipboard helpers for GNOME Wayland, Linux X11, and Windows.

## Repository layout

- `SPEC.md` — canonical storage contract, secret-filtering rules, and move
  safety guarantees.
- `gnome/clipboard-saver/` — GNOME Shell extension (`clipboard-image-saver@ernop`,
  GNOME 50 Wayland). Installer: `gnome/install-clipboard-saver.sh`.
- `gnome/snip-clipboard/` — GNOME Shell extension (`snip-clipboard@ef`) for
  zero-overlay `Print` / `Alt+Print` / `Shift+Print` capture straight to the
  clipboard. Installer: `gnome/install-snip-clipboard.sh`.
- `linux-x11/` — GTK/X11 clipboard saver (`linux-clipboard-saver.py`), shared
  storage/secret module (`clipboard_storage.py`), X11 screenshot helper
  (`screenshot-to-clipboard.py`), monthly-to-daily migration helper
  (`split-monthly-clipboard-folders.py`), and installers
  (`install-clipboard-saver.sh`, `install-cinnamon-screenshot-keys.sh`).
- `windows/` — Windows clipboard watcher (`SaveClipboardWatcher.ps1`), daily
  storage and secret module (`ClipboardStorage.ps1`), Scheduled Task installers
  (`install-clipboard-watcher.ps1`, `fix-clipboard-watcher-task.ps1`),
  `README.md`, and `RELIABILITY.md`.
- `tests/` — shared test fixtures (`cases.json`, `secret-cases.json`) and
  platform test suites (`test-storage.js`, `test-capture.cjs`,
  `test_storage.py`, `test_x11_capture.py`, `test-storage.ps1`, `run-all.sh`).

## Guardrails

- **Public repository:** Keep personal hostnames, usernames, local archive
  counts, private repo names, and secrets out of code, tests, and docs.
- **No clipboard polling:** Every saver must remain strictly event-driven.
  Polling `wl-paste` or similar breaks desktop focus and dismisses context
  menus.
- **Never write back to the clipboard** from any saver.
- **Never disable a live clipboard saver** during testing or maintenance.
- **Keep all three implementations in sync:** Any change to secret filtering or
  daily-archive naming must update `gnome/clipboard-saver/secrets.js` /
  `storage.js`, `linux-x11/clipboard_storage.py`, and
  `windows/ClipboardStorage.ps1` together and pass all shared cases in
  `tests/cases.json` and `tests/secret-cases.json`.
- **Bounded regex repetitions only:** Every secret-filter repetition must have
  an explicit upper bound (for example `{20}` or `{40,4096}`, never `{20,}`) so
  multi-megabyte clips do not throw `"too much recursion"` in GJS.
- **GNOME `GBytes` lifetime:** In `gnome/clipboard-saver/extension.js`,
  `St.Clipboard.get_content` passes `GBytes` transfer-none; always copy bytes
  synchronously inside the callback (`new GLib.Bytes(bytes.get_data())`) before
  resolving.
- **Capital `S` in `~/Screenshots`:** The Linux directory contract is
  `~/Screenshots` (Windows: `C:\Screenshots`).

## Running tests

Run all five test suites:

```sh
bash tests/run-all.sh
```

PowerShell (`pwsh`) is checked on `PATH` and at `~/.dotnet/tools/pwsh`.
Windows live clipboard / Task Scheduler behavior is not exercised on Linux;
`tests/test-storage.ps1` validates PowerShell storage logic, secret filtering,
process-completion event handling, and syntax of all `windows/*.ps1` scripts.
