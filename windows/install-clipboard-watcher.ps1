# Install, update, or rebuild the SaveClipboardWatcher scheduled task.
#
# Behavior:
# - If SaveClipboardWatcher does not exist: creates a user-level task with dual
#   triggers and starts it (works without admin rights).
# - If SaveClipboardWatcher already exists:
#   - When run elevated or with -Rebuild: stops the watcher, replaces the task
#     with the canonical always-running settings pointing at this repo, and starts it.
#   - When run non-elevated without -Rebuild: repoints the task action at this
#     repo's SaveClipboardWatcher.ps1 and restarts it. If an older admin-owned
#     task denies modification, fails loudly — re-run from an elevated PowerShell.
#
# Why dual triggers (external timer beats internal retry):
# - After reboot, Windows can kill an early logon process (0xC000013A); internal
#   retry loops die with the process, and RestartInterval misses forced kills.
# - Trigger 1 (Logon + 30s delay): starts cleanly after reboot.
# - Trigger 2 (Periodic every 5 min for 9999 days): guarantees ongoing recovery
#   even after manual Start-ScheduledTask (logon-trigger repetition only arms
#   after a natural logon). [TimeSpan]::MaxValue is rejected by Task Scheduler.
# - MultipleInstances=IgnoreNew: repeat ticks do not disturb a running watcher.
# - conhost.exe --headless: avoids flashing a Windows Terminal window every 5 min.

param(
    [switch] $Rebuild
)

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

function Stop-WatcherProcesses {
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch { }
    Get-CimInstance Win32_Process |
        Where-Object { $_.CommandLine -like '*SaveClipboardWatcher.ps1*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

function Register-WatcherTask {
    $TriggerLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $TriggerLogon.Delay = "PT30S"

    $TriggerPeriodic = New-ScheduledTaskTrigger -Once -At (Get-Date) `
        -RepetitionInterval (New-TimeSpan -Minutes 5) `
        -RepetitionDuration (New-TimeSpan -Days 9999)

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
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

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

    if ($isAdmin -or $Rebuild) {
        Stop-WatcherProcesses
        try {
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        }
        catch {
            throw "Failed to replace existing task '$TaskName'. Re-run from an elevated PowerShell. Underlying error: $($_.Exception.Message)"
        }
        Register-WatcherTask
        Start-ScheduledTask -TaskName $TaskName
        Write-Host "Rebuilt and started scheduled task '$TaskName' with canonical always-running settings."
        Write-Host "Script: $ScriptPath"
        return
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
            throw "Failed to repoint existing task '$TaskName' to '$ScriptPath'. If this task was created elevated, re-run .\windows\install-clipboard-watcher.ps1 from an elevated PowerShell. Underlying error: $($_.Exception.Message)"
        }
    }

    Stop-WatcherProcesses
    Start-ScheduledTask -TaskName $TaskName

    if ($needsUpdate) {
        Write-Host "Updated task '$TaskName' to run from: $ScriptPath"
    } else {
        Write-Host "Restarted task '$TaskName' (already pointing at: $ScriptPath)"
    }
    return
}

Register-WatcherTask
Start-ScheduledTask -TaskName $TaskName

Write-Host "Installed and started scheduled task '$TaskName'."
Write-Host "  - Logon trigger with 30s delay (for post-reboot)"
Write-Host "  - Periodic trigger every 5 minutes (for ongoing persistence)"
Write-Host "  - MultipleInstances=IgnoreNew"
Write-Host "Script: $ScriptPath"
