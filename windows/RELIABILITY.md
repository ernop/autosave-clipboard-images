# Reliability Pattern: External Timer Beats Internal Retry

This document explains how `SaveClipboardWatcher` is kept running reliably on
Windows, and why simpler alternatives fail.

## The Problem

After a Windows restart (especially after Windows Update):

1. Machine boots
2. Auto-logon triggers the scheduled task immediately
3. PowerShell starts the script
4. Windows terminates it (`0xC000013A` = `STATUS_CONTROL_C_EXIT`) because the desktop session is not ready yet
5. Task goes to `Ready` state and stops retrying

## What Does Not Work

### In-process retry loops

If Windows kills the process during startup, internal retry logic dies with it.
In-process logic cannot survive external termination.

### `RestartInterval` / `RestartCount` alone

Task Scheduler's restart settings only fire on task failure (non-zero exit).
External termination (`0xC000013A`) during boot is not always treated as a
restartable failure; the task sits in `Ready` state.

### A separate watchdog task

A second scheduled task that checks whether the process is running still relies
on Task Scheduler. It adds moving parts without adding independent reliability.

### Single logon trigger with repetition

Repetition on an `AtLogOn` trigger is tied to the trigger event itself. If the
task is started manually (`Start-ScheduledTask`), the logon trigger did not fire
and its repetition never activates (`NextRunTime` remains null).

## The Fix: Dual Triggers + `MultipleInstances=IgnoreNew`

Register two triggers on the same task:

```powershell
# Trigger 1: Logon with startup delay (post-reboot)
$TriggerLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$TriggerLogon.Delay = "PT30S"

# Trigger 2: Periodic every 5 minutes (ongoing persistence)
# Note: [TimeSpan]::MaxValue is rejected by Task Scheduler; use 9999 days.
$TriggerPeriodic = New-ScheduledTaskTrigger -Once -At (Get-Date) `
    -RepetitionInterval (New-TimeSpan -Minutes 5) `
    -RepetitionDuration (New-TimeSpan -Days 9999)

$Settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Seconds 0) `
    -MultipleInstances IgnoreNew

Register-ScheduledTask ... -Trigger @($TriggerLogon, $TriggerPeriodic) -Settings $Settings ...
```

How it works:

1. The logon trigger starts the watcher 30 seconds after login (giving the desktop session time to initialize).
2. The periodic trigger fires every 5 minutes regardless of how the task was started.
3. While the watcher is alive, `MultipleInstances=IgnoreNew` ignores the periodic trigger without disturbing it.
4. If the process dies for any reason, Task Scheduler starts it again within 5 minutes.

## Gotchas

- Do not pass `[TimeSpan]::MaxValue` for `RepetitionDuration` — Task Scheduler rejects it as out of range. Use `New-TimeSpan -Days 9999`.
- Always set `RepetitionDuration` alongside `RepetitionInterval`; omitting it leaves the duration empty.
- Wrap `powershell.exe` in `conhost.exe --headless` so Windows Terminal does not flash a window on every 5-minute trigger.
- Verify `NextRunTime` is populated on the task after registration (`Get-ScheduledTaskInfo -TaskName SaveClipboardWatcher`).
