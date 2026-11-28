# Rebuild the SaveClipboardWatcher scheduled task with always-running settings.
#
# Run elevated (as administrator) once to replace an older or admin-owned task
# with a user-level task using TWO TRIGGERS:
#   1. Logon trigger with 30s delay (post-reboot startup)
#   2. Periodic trigger every 5 minutes (ongoing persistence)
#
# See windows/RELIABILITY.md for full explanation.
#
# Usage (from elevated PowerShell at repo root):
#   .\windows\fix-clipboard-watcher-task.ps1

#Requires -RunAsAdministrator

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

Write-Host "Stopping existing watcher processes..."
Get-CimInstance Win32_Process |
    Where-Object { $_.CommandLine -like '*SaveClipboardWatcher*' } |
    ForEach-Object {
        Write-Host "  Stopping PID $($_.ProcessId)"
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    }

$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($existingTask) {
    Write-Host "Removing old task '$TaskName'..."
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

Write-Host "Creating new task with always-running settings..."

$Action = New-ScheduledTaskAction `
    -Execute "$env:WINDIR\System32\conhost.exe" `
    -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`"" `
    -WorkingDirectory $RepoRoot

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

Write-Host ""
Write-Host "Done! Task '$TaskName' recreated with always-running settings:"
Write-Host "  - Logon trigger with 30s delay (for post-reboot)"
Write-Host "  - Periodic trigger every 5 minutes (for ongoing persistence)"
Write-Host "  - MultipleInstances=IgnoreNew (running instance not disturbed)"
Write-Host "  - Runs on battery, no time limit"
Write-Host ""
Write-Host "Script: $ScriptPath"

Start-Sleep -Seconds 1
$proc = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*SaveClipboardWatcher*' }
if ($proc) {
    Write-Host "Watcher is running (PID $($proc.ProcessId))"
} else {
    Write-Warning "Watcher process not found - check Task Scheduler for errors"
}
