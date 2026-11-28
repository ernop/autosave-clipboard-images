# Install or update the SaveClipboardWatcher scheduled task to run from this repo.
#
# Behavior:
# - If SaveClipboardWatcher already exists: updates its action to point directly
#   at windows\SaveClipboardWatcher.ps1 in this repo (wrapped in conhost --headless)
#   and restarts the watcher. Works without admin rights for user-level tasks; if an
#   older admin-owned task denies modification, run .\windows\fix-clipboard-watcher-task.ps1
#   from an elevated PowerShell once.
# - If the task does not exist: creates a user-level task with dual triggers
#   (logon + 5-minute periodic persistence) and starts it.
#
# Reliability pattern (see windows/RELIABILITY.md):
# - TWO TRIGGERS: Logon (post-reboot) + Periodic every 5 min (ongoing persistence)
# - Logon trigger's repetition only activates after natural logon, so periodic is essential
# - MultipleInstances=IgnoreNew (running instance isn't disturbed by repeat triggers)
# - [TimeSpan]::MaxValue is rejected by Task Scheduler; use 9999 days instead

$ErrorActionPreference = "Stop"

$TaskName = "SaveClipboardWatcher"
$Description = "Monitors clipboard and saves text/images to disk without modifying clipboard contents."

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$ScriptPath = Join-Path $RepoRoot "windows\SaveClipboardWatcher.ps1"
$StoragePath = Join-Path $RepoRoot "windows\ClipboardStorage.ps1"

if (-not (Test-Path -LiteralPath $ScriptPath)) {
    throw "Expected watcher script not found: $ScriptPath"
}
if (-not (Test-Path -LiteralPath $StoragePath)) {
    throw "Expected daily storage script not found: $StoragePath"
}

$Action = New-ScheduledTaskAction `
    -Execute "$env:WINDIR\System32\conhost.exe" `
    -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`"" `
    -WorkingDirectory $RepoRoot

$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($existingTask) {
    $actions = @($existingTask.Actions)
    $isExpectedAction = ($actions.Count -eq 1) -and (
        ($actions[0].Execute -match 'powershell\.exe') -or
        ($actions[0].Execute -match 'conhost\.exe' -and $actions[0].Arguments -match 'powershell\.exe')
    )
    if (-not $isExpectedAction) {
        throw "Existing task '$TaskName' has an unexpected action; refusing to modify."
    }

    $needsUpdate = (
        $actions[0].Execute -ne $Action.Execute -or
        $actions[0].Arguments -ne $Action.Arguments -or
        $actions[0].WorkingDirectory -ne $Action.WorkingDirectory
    )
    if ($needsUpdate) {
        try {
            Set-ScheduledTask -TaskName $TaskName -Action $Action | Out-Null
        }
        catch {
            throw "Failed to repoint existing task '$TaskName' to '$ScriptPath'. If this task was created elevated, run .\windows\fix-clipboard-watcher-task.ps1 from an elevated PowerShell. Underlying error: $($_.Exception.Message)"
        }
    }

    # Stop any existing watcher process (including one launched from a previous repo path) and restart.
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch { }
    Get-CimInstance Win32_Process |
        Where-Object { $_.CommandLine -like '*SaveClipboardWatcher.ps1*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

    Start-ScheduledTask -TaskName $TaskName

    if ($needsUpdate) {
        Write-Host "Updated task '$TaskName' to run from: $ScriptPath"
    } else {
        Write-Host "Restarted task '$TaskName' (already pointing at: $ScriptPath)"
    }
    return
}

# No existing task: create a user-level task (works without admin rights).
$TriggerLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$TriggerLogon.Delay = "PT30S"

$TriggerPeriodic = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 9999)

$Settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Seconds 0) `
    -MultipleInstances IgnoreNew

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $Action `
    -Trigger @($TriggerLogon, $TriggerPeriodic) `
    -Settings $Settings `
    -Description $Description `
    -RunLevel Limited | Out-Null

Start-ScheduledTask -TaskName $TaskName

Write-Host "Installed and started scheduled task '$TaskName'."
Write-Host "  - Logon trigger with 30s delay (for post-reboot)"
Write-Host "  - Periodic trigger every 5 minutes (for ongoing persistence)"
Write-Host "  - MultipleInstances=IgnoreNew"
Write-Host "Script: $ScriptPath"
