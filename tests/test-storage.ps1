$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../windows/ClipboardStorage.ps1')
function Assert($Condition, $Message) { if (-not $Condition) { throw $Message } }
$cases = Get-Content -Raw (Join-Path $PSScriptRoot 'cases.json') | ConvertFrom-Json
foreach ($case in $cases) {
    $failed = $false
    try { $actual = Get-ClipboardArchiveFolder $case.name ([datetime]$case.modified) ([datetime]$case.now) }
    catch { $failed = $true }
    if ($case.error) { Assert $failed "Expected invalid date: $($case.name)" }
    else { Assert (-not $failed -and $actual -eq $case.folder) "Policy: $($case.name) returned $actual" }
}
$secretCases = Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot 'secret-cases.json') | ConvertFrom-Json
foreach ($case in $secretCases) {
    $text = if ($case.PSObject.Properties['parts']) { $case.parts -join '' } else { $case.text }
    Assert ((Test-ClipboardSecret $text) -eq $case.secret) "Secret: $($case.why)"
}
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('clipboard-storage-ps-' + [guid]::NewGuid())
[System.IO.Directory]::CreateDirectory($root) | Out-Null
$old = Join-Path $root '20250515123456.png'
[System.IO.File]::WriteAllText($old, 'original')
$before = [System.IO.File]::GetLastWriteTimeUtc($old)
$current = Join-Path $root '20260923123456.txt'
[System.IO.File]::WriteAllText($current, 'current')
$target = Join-Path $root '2025-05-15-images'
[System.IO.Directory]::CreateDirectory($target) | Out-Null
$collision = Join-Path $root '20250515123457.png'
$collisionTarget = Join-Path $target '20250515123457.png'
[System.IO.File]::WriteAllText($collision, 'source')
[System.IO.File]::WriteAllText($collisionTarget, 'destination')
$result = Move-CompletedClipboardDays $root ([datetime]'2026-09-23')
Assert ($result.moved -eq 1 -and $result.errors.Count -eq 1) ($result | ConvertTo-Json)
$moved = Join-Path $target '20250515123456.png'
Assert ([System.IO.File]::ReadAllText($moved) -eq 'original') 'Move contents'
Assert ([System.IO.File]::GetLastWriteTimeUtc($moved) -eq $before) 'Modified time'
Assert ([System.IO.File]::ReadAllText($collision) -eq 'source') 'Collision source'
Assert ([System.IO.File]::ReadAllText($collisionTarget) -eq 'destination') 'Collision destination'
Assert ([System.IO.File]::Exists($current)) 'Current day'
Assert ((Move-CompletedClipboardDays $root ([datetime]'2026-09-23')).moved -eq 0) 'Rerun'
[System.IO.File]::Delete($collisionTarget)
Assert ((Move-CompletedClipboardDays $root ([datetime]'2026-09-23')).moved -eq 1) 'Resume'
Assert ((Move-CompletedClipboardDays $root ([datetime]'2026-09-24')).moved -eq 1) 'Rollover'
Write-Output "PASS PowerShell: $($cases.Count) policy cases, $($secretCases.Count) secret cases, moves, collisions, metadata, resume, rollover"
[System.IO.Directory]::Delete($root, $true)
foreach ($psFile in 'SaveClipboardWatcher.ps1', 'ClipboardStorage.ps1', 'install-clipboard-watcher.ps1', 'fix-clipboard-watcher-task.ps1') {
    $tokens = $null; $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $PSScriptRoot "../windows/$psFile"), [ref]$tokens, [ref]$errors) | Out-Null
    Assert ($errors.Count -eq 0) ("${psFile}: " + ($errors | Out-String))
}
Write-Output 'PASS PowerShell script syntax'

# Exercise the real event handler: event actions have a separate script scope.
$watcherPath = Join-Path $PSScriptRoot '../windows/SaveClipboardWatcher.ps1'
$ast = [System.Management.Automation.Language.Parser]::ParseFile($watcherPath, [ref]$tokens, [ref]$errors)
$startFunction = $ast.FindAll({param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $node.Name -eq 'Start-DailyArchive'
}, $true)[0].Extent.Text
if ($PSVersionTable.PSEdition -eq 'Core') {
    $executable = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $startFunction = $startFunction.Replace("(Join-Path `$PSHOME 'powershell.exe')", "'" + $executable.Replace("'", "''") + "'")
    if (-not $IsWindows) { $startFunction = $startFunction.Replace('-WindowStyle Hidden ', '') }
}
Invoke-Expression $startFunction
$processRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('clipboard-events-' + [guid]::NewGuid())
[System.IO.Directory]::CreateDirectory($processRoot) | Out-Null
$child = Join-Path $processRoot 'child.ps1'
$countPath = Join-Path $processRoot 'count.txt'
[System.IO.File]::WriteAllText($countPath, '')
[System.IO.File]::WriteAllText($child, 'param($Root); Start-Sleep -Milliseconds 100; [System.IO.File]::AppendAllText($Root, "done`n")')
$script:archiveState = @{ Process = $null; Pending = $false; Script = $child; Root = $countPath }
Start-DailyArchive
Start-DailyArchive
$deadline = (Get-Date).AddSeconds(10)
while ((Get-Date) -lt $deadline -and @([System.IO.File]::ReadAllLines($countPath)).Count -lt 2) {
    Wait-Event -Timeout 1 | Out-Null
}
Assert (@([System.IO.File]::ReadAllLines($countPath)).Count -eq 2) 'Pending archive resumes after child completion'
Write-Output 'PASS PowerShell archive completion events and pending rerun'

# The watcher's own Save-ClipboardText skips short clips, keys and passwords, and logs no clip text.
foreach ($name in 'Get-StringHash', 'Save-ClipboardText') {
    $definition = $ast.FindAll({param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $true)[0].Extent.Text
    Invoke-Expression $definition
}
$script:activity = [System.Collections.Generic.List[string]]::new()
function Write-Activity { param([string] $Message) $script:activity.Add($Message) }
$script:textHashes = [System.Collections.Generic.HashSet[string]]::new()
$saveDirectory = Join-Path $processRoot 'saved'
[System.IO.Directory]::CreateDirectory($saveDirectory) | Out-Null
Save-ClipboardText -Text 'see you at 5, ok?' -Captured ([datetime]'2026-10-12T00:22:23')
Save-ClipboardText -Text 'Hunter2!Secret' -Captured ([datetime]'2026-10-12T00:22:24')
Save-ClipboardText -Text 'A note about the roof leak' -Captured ([datetime]'2026-10-12T00:22:25')
$saved = @([System.IO.Directory]::GetFiles($saveDirectory) | ForEach-Object { [System.IO.Path]::GetFileName($_) })
Assert ($saved.Count -eq 1 -and $saved[0] -eq 'Anoteabouttherooflea_20261012_002225.txt') ($saved -join ', ')
Assert (@($script:activity -eq 'Skipped a short or secret-looking clip').Count -eq 2) ($script:activity -join "`n")
Assert (@($script:activity -match 'see you|Hunter2|Anote|roof').Count -eq 0) ($script:activity -join "`n")

# An event action reaches the rule the way the watcher's does: through a function of the script
# that dot-sourced ClipboardStorage.ps1, in a process started with -File.
$eventScript = Join-Path $processRoot 'event.ps1'
$eventOut = Join-Path $processRoot 'event.txt'
[System.IO.File]::WriteAllText($eventScript, @'
param($Storage, $Out)
. $Storage
function Save-Text { param([string] $Text) [System.IO.File]::WriteAllText($Out, [string](Test-ClipboardSecret $Text)) }
$timer = [System.Timers.Timer]::new(50)
$timer.AutoReset = $false
$null = Register-ObjectEvent -InputObject $timer -EventName Elapsed -Action { Save-Text 'Hunter2!Secret' }
$timer.Start()
$deadline = (Get-Date).AddSeconds(10)
while ((Get-Date) -lt $deadline -and -not [System.IO.File]::Exists($Out)) { Start-Sleep -Milliseconds 50 }
'@)
$shell = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Core') { if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' } } else { 'powershell.exe' })
& $shell -NoProfile -File $eventScript -Storage (Join-Path $PSScriptRoot '../windows/ClipboardStorage.ps1') -Out $eventOut
Assert ([System.IO.File]::Exists($eventOut) -and [System.IO.File]::ReadAllText($eventOut) -eq 'True') 'Event action reaches Test-ClipboardSecret'
[System.IO.Directory]::Delete($processRoot, $true)
Write-Output 'PASS PowerShell: short clips, keys and passwords not saved, no clip text in the log, rule reachable from event actions'
