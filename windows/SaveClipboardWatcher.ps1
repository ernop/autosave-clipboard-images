<#
.SYNOPSIS
  Monitors the Windows clipboard, saving unique text and image contents to disk.

.DESCRIPTION
  Uses Windows clipboard notifications (AddClipboardFormatListener) instead of polling.
  This is notified AFTER clipboard operations complete, avoiding interference with
  other applications' clipboard writes.

  Saves:
  - Text -> .txt
  - Images -> .png

  IMPORTANT: This script intentionally does NOT write back to the clipboard.

.NOTES
  Requires Windows PowerShell 5.1+ and access to System.Windows.Forms / System.Drawing assemblies.
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Import clipboard listener APIs
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class ClipboardNotifier : NativeWindow, IDisposable
{
    private const int WM_CLIPBOARDUPDATE = 0x031D;
    
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool AddClipboardFormatListener(IntPtr hwnd);
    
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool RemoveClipboardFormatListener(IntPtr hwnd);
    
    public event EventHandler ClipboardChanged;
    
    public ClipboardNotifier()
    {
        // Create a message-only window (invisible, no taskbar, no alt-tab)
        CreateParams cp = new CreateParams();
        cp.Parent = (IntPtr)(-3); // HWND_MESSAGE
        CreateHandle(cp);
        
        if (!AddClipboardFormatListener(Handle))
        {
            throw new Exception("Failed to add clipboard format listener: " + Marshal.GetLastWin32Error());
        }
    }
    
    protected override void WndProc(ref Message m)
    {
        if (m.Msg == WM_CLIPBOARDUPDATE)
        {
            var handler = ClipboardChanged;
            if (handler != null)
            {
                handler(this, EventArgs.Empty);
            }
        }
        base.WndProc(ref m);
    }
    
    public void Dispose()
    {
        RemoveClipboardFormatListener(Handle);
        DestroyHandle();
    }
}
"@ -ReferencedAssemblies System.Windows.Forms

$ErrorActionPreference = 'Stop'

# Single source of truth: adjust here (or later wire to a config file).
$saveDirectory = 'C:\Screenshots'

if (-not (Test-Path -Path $saveDirectory)) {
    New-Item -Path $saveDirectory -ItemType Directory | Out-Null
}

# Activity log: written to console AND to a file, so saves are observable even
# when the watcher runs with -WindowStyle Hidden (scheduled task launcher).
$script:logPath = Join-Path -Path $saveDirectory -ChildPath 'watcher.log'

function Write-Activity {
    param(
        [Parameter(Mandatory)]
        [string] $Message
    )

    $stamped = '[{0}] {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message
    Write-Host $stamped
    try {
        Add-Content -Path $script:logPath -Value $stamped -Encoding UTF8
    }
    catch {
        # Never let logging failure kill the watcher.
    }
}

$script:textHashes = [System.Collections.Generic.HashSet[string]]::new()
$script:imageHashes = [System.Collections.Generic.HashSet[string]]::new()

function Get-StringHash {
    param(
        [Parameter(Mandatory)]
        [string] $InputString
    )

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($InputString)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash($bytes)
    }
    finally {
        $sha.Dispose()
    }
    return ([System.BitConverter]::ToString($hashBytes) -replace '-')
}

function Get-ImageHash {
    param(
        [Parameter(Mandatory)]
        [System.Drawing.Image] $Image
    )

    $memoryStream = New-Object System.IO.MemoryStream
    try {
        $Image.Save($memoryStream, [System.Drawing.Imaging.ImageFormat]::Png)
        $bytes = $memoryStream.ToArray()
    }
    finally {
        $memoryStream.Dispose()
    }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash($bytes)
    }
    finally {
        $sha.Dispose()
    }
    return ([System.BitConverter]::ToString($hashBytes) -replace '-')
}

function Save-ClipboardText {
    param(
        [Parameter(Mandatory)]
        [string] $Text,
        [datetime] $Captured
    )

    if (Test-ClipboardSecret $Text) {
        Write-Activity 'Skipped a short or secret-looking clip'
        return
    }
    $hash = Get-StringHash -InputString $Text
    if (-not $script:textHashes.Add($hash)) {
        return
    }

    $prefix = ($Text -replace '[^0-9A-Za-z]', '')
    if ($prefix.Length -gt 20) {
        $prefix = $prefix.Substring(0, 20)
    }

    if ([string]::IsNullOrWhiteSpace($prefix)) {
        $prefix = 'text'
    }

    $timestamp = $Captured.ToString('yyyyMMdd_HHmmss')
    $fileName = "{0}_{1}.txt" -f $prefix, $timestamp
    $filePath = Join-Path -Path $saveDirectory -ChildPath $fileName

    Set-Content -Path $filePath -Value $Text -Encoding UTF8
    # A text clip's name starts with its text, and this log sits in the saved folder.
    Write-Activity ('Saved text ({0} characters)' -f $Text.Length)
}

function Save-ClipboardImage {
    param(
        [Parameter(Mandatory)]
        [System.Drawing.Image] $Image,
        [datetime] $Captured
    )

    $hash = Get-ImageHash -Image $Image
    if (-not $script:imageHashes.Add($hash)) {
        return
    }

    $timestamp = $Captured.ToString('yyyyMMdd_HHmmss')
    $fileName = "{0}.png" -f $timestamp
    $filePath = Join-Path -Path $saveDirectory -ChildPath $fileName

    $Image.Save($filePath, [System.Drawing.Imaging.ImageFormat]::Png)
    Write-Activity ("Saved image ({0}x{1}) -> {2}" -f $Image.Width, $Image.Height, $filePath)
}

function Handle-ClipboardChange {
    $captured = Get-Date
    Check-ArchiveDay
    # Small delay to ensure clipboard operation is fully complete
    Start-Sleep -Milliseconds 50
    
    try {
        $dataObject = [System.Windows.Forms.Clipboard]::GetDataObject()
        if ($null -eq $dataObject) {
            return
        }
        # Password managers add these formats so that clipboard monitors leave the clip alone.
        foreach ($format in 'ExcludeClipboardContentFromMonitorProcessing', 'Clipboard Viewer Ignore') {
            if ($dataObject.GetDataPresent($format)) {
                Write-Activity 'Skipped a clip a password manager marked secret'
                return
            }
        }

        # Check for image FIRST (before text) because many image copies include text metadata
        if ($dataObject.GetDataPresent([System.Windows.Forms.DataFormats]::Bitmap)) {
            $bitmap = [System.Drawing.Bitmap]$dataObject.GetData([System.Windows.Forms.DataFormats]::Bitmap)
            if ($null -ne $bitmap) {
                try {
                    Save-ClipboardImage -Image $bitmap -Captured $captured
                }
                finally {
                    $bitmap.Dispose()
                }
            }
        }
        elseif ($dataObject.GetDataPresent([System.Windows.Forms.DataFormats]::Text)) {
            $text = [string]$dataObject.GetData([System.Windows.Forms.DataFormats]::Text)
            if (-not [string]::IsNullOrWhiteSpace($text)) {
                Save-ClipboardText -Text $text -Captured $captured
            }
        }
    }
    catch {
        # Log but don't crash - clipboard might be locked momentarily
        Write-Warning "Clipboard access error: $_"
    }
    if ($captured.Date -lt (Get-Date).Date) {
        Start-DailyArchive
    }
}

# Archiving runs in a child process so an existing archive cannot delay capture.
$script:archiveScript = Join-Path $PSScriptRoot 'ClipboardStorage.ps1'
if (-not (Test-Path -LiteralPath $script:archiveScript)) {
    throw "Missing daily storage code: $script:archiveScript. Run the installer."
}
# Test-ClipboardSecret, for Save-ClipboardText.
. $script:archiveScript
$script:archiveState = @{ Process = $null; Pending = $false; Script = $script:archiveScript; Root = $saveDirectory }
$script:archiveDay = (Get-Date).ToString('yyyy-MM-dd')

function Start-DailyArchive {
    param([hashtable] $ArchiveState = $script:archiveState)
    if ($ArchiveState.Process -and -not $ArchiveState.Process.HasExited) {
        $ArchiveState.Pending = $true
        return
    }
    $ArchiveState.Pending = $false
    $arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Root "{1}"' -f $ArchiveState.Script, $ArchiveState.Root
    $process = [System.Diagnostics.Process]::new()
    $ArchiveState.Process = $process
    $process.StartInfo = [System.Diagnostics.ProcessStartInfo]::new(
        (Join-Path $PSHOME 'powershell.exe'), $arguments)
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.EnableRaisingEvents = $true
    # Event actions have their own script scope; pass shared state explicitly.
    $null = Register-ObjectEvent -InputObject $process -EventName Exited -MessageData $ArchiveState -Action {
        if ($event.MessageData.Pending) { Start-DailyArchive -ArchiveState $event.MessageData }
        if ($event.MessageData.Process -eq $event.Sender) { $event.MessageData.Process = $null }
        $event.Sender.Dispose()
        Unregister-Event -SourceIdentifier $event.SourceIdentifier
        Remove-Job -Id $eventSubscriber.Action.Id -Force
    }
    $null = $process.Start()
}

function Check-ArchiveDay {
    $day = (Get-Date).ToString('yyyy-MM-dd')
    if ($day -ne $script:archiveDay) {
        $script:archiveDay = $day
        Start-DailyArchive
    }
}

function Set-ArchiveTimer {
    $now = Get-Date
    $next = $now.Date.AddDays(1)
    $script:archiveTimer.Interval = [int][Math]::Max(1000, ($next - $now).TotalMilliseconds)
    $script:archiveTimer.Start()
}

$script:archiveTimer = [System.Windows.Forms.Timer]::new()
$script:archiveTimer.add_Tick({
    $script:archiveTimer.Stop()
    Check-ArchiveDay
    Set-ArchiveTimer
})
Start-DailyArchive
Set-ArchiveTimer

# Create the clipboard notifier (hidden message-only window)
$notifier = New-Object ClipboardNotifier

# Register the event handler
$null = Register-ObjectEvent -InputObject $notifier -EventName ClipboardChanged -Action {
    Handle-ClipboardChange
}

Write-Activity "Clipboard watcher started (notification-based, no polling). Saving to: $saveDirectory"
Write-Host "Press Ctrl+C to stop."

# Keep the script running and processing Windows messages
try {
    while ($true) {
        # Process Windows messages (required for the notification to work)
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 100
    }
}
finally {
    $script:archiveTimer.Dispose()
    $notifier.Dispose()
}
