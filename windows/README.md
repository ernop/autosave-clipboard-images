# Windows Clipboard Watcher

Monitors the Windows clipboard and saves every new text snippet and image to
`C:\Screenshots` automatically. Runs invisibly in the background via a Windows
Scheduled Task.

Daily storage rules, secret filtering, and cross-platform behavior:
[SPEC.md](../SPEC.md).

## What it does

- **Event-driven monitoring:** Uses the Win32 `AddClipboardFormatListener` API
  via a hidden message-only window (`HWND_MESSAGE`), so it reacts immediately
  when the clipboard changes without polling.
- **Saves to `C:\Screenshots`:**
  - Images: `yyyyMMdd_HHmmss.png`
  - Text: `<first-20-alphanumerics>_yyyyMMdd_HHmmss.txt`
- **Archives completed days** at startup and midnight (in a separate child
  PowerShell process so archive work never stalls capture) into
  `YYYY-MM-DD-images` and `YYYY-MM-DD-txt`. Today's files remain in the root.
  Moves never overwrite; conflicts are reported.
- **Skips short clips, password-manager clips, keys, and passwords:** Clips
  marked with `ExcludeClipboardContentFromMonitorProcessing` or
  `Clipboard Viewer Ignore`, clips of 18 characters or fewer, and keys/tokens/
  passwords are not saved (see [SPEC.md](../SPEC.md)).
- **Timestamps at capture initiation**, before reading or encoding data.
- **Deduplicates** by SHA-256 for the process lifetime.
- **Never modifies the clipboard**, so Snipping Tool and image copy/paste keep
  working.

## Observing activity

Activity is written to stdout and appended to:

    C:\Screenshots\watcher.log

Live-tail it:

```powershell
Get-Content C:\Screenshots\watcher.log -Wait
```

Text clips are logged by character count without their filenames (because text
filenames start with the clip's text).

## The Scheduled Task

Runs as the current user, hidden, with dual triggers (logon + 5-minute periodic
re-trigger). See [RELIABILITY.md](RELIABILITY.md) for the rationale.

- Task name: **`SaveClipboardWatcher`**
- Command: `conhost.exe --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "<repo>\windows\SaveClipboardWatcher.ps1"`

`conhost --headless` prevents Windows Terminal (when set as the default console
host) from flashing a window on every 5-minute trigger.

## Install / update

From the repo root:

```powershell
.\windows\install-clipboard-watcher.ps1
```

Creates the user-level scheduled task if absent, or repoints an existing
user-level task to this repo and restarts it.

If an older task was registered elevated and denies modification, rebuild it
once from an elevated PowerShell:

```powershell
.\windows\fix-clipboard-watcher-task.ps1
```

## Verify / restart

```powershell
# Is it running?
Get-CimInstance Win32_Process |
  Where-Object { $_.CommandLine -match '-File.*SaveClipboardWatcher\.ps1' } |
  Select-Object ProcessId, CreationDate

# Task state
Get-ScheduledTask -TaskName SaveClipboardWatcher | Select-Object TaskName, State

# Restart
Get-CimInstance Win32_Process |
  Where-Object { $_.CommandLine -match '-File.*SaveClipboardWatcher\.ps1' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-ScheduledTask -TaskName SaveClipboardWatcher
```

After a fresh launch, the process spends ~2 seconds compiling the inline C#
notifier (`Add-Type`) before writing its startup line to `watcher.log`.

## Known limitation

Images are read from the `Bitmap` clipboard format, which covers screenshots
(Snipping Tool, PrtScn) and most app copies. Sources that expose an image only
as PNG/DIB may be missed unless `[System.Windows.Forms.Clipboard]::GetImage()`
is also checked.

## Files

| File | Purpose |
|---|---|
| `SaveClipboardWatcher.ps1` | Event-driven clipboard watcher and logger |
| `ClipboardStorage.ps1` | Daily archive organizer and secret filter (dot-sourced by watcher, also runnable standalone) |
| `install-clipboard-watcher.ps1` | Install, repoint, and restart the Scheduled Task |
| `fix-clipboard-watcher-task.ps1` | Elevated one-time rebuild of the Scheduled Task |
| `RELIABILITY.md` | Why the task uses dual triggers instead of in-process retry or a watchdog |
