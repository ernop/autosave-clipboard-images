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
$archives = Join-Path $root 'archives'
[System.IO.Directory]::CreateDirectory($archives) | Out-Null
$old = Join-Path $root '20250515123456.png'
[System.IO.File]::WriteAllText($old, 'original')
$before = [System.IO.File]::GetLastWriteTimeUtc($old)
$current = Join-Path $root '20260923123456.txt'
[System.IO.File]::WriteAllText($current, 'current')
$target = Join-Path $archives '2025-05-15-images'
[System.IO.Directory]::CreateDirectory($target) | Out-Null
$collision = Join-Path $root '20250515123457.png'
$collisionTarget = Join-Path $target '20250515123457.png'
[System.IO.File]::WriteAllText($collision, 'source')
[System.IO.File]::WriteAllText($collisionTarget, 'destination')

$legacyDir = Join-Path $root '2025-05-14-images'
[System.IO.Directory]::CreateDirectory($legacyDir) | Out-Null
$legacyFile = Join-Path $legacyDir '20250514111111.png'
[System.IO.File]::WriteAllText($legacyFile, 'legacy')
$legacyBefore = [System.IO.File]::GetLastWriteTimeUtc($legacyFile)

$mergeSrc = Join-Path $root '2025-05-15-txt'
[System.IO.Directory]::CreateDirectory($mergeSrc) | Out-Null
[System.IO.File]::WriteAllText((Join-Path $mergeSrc 'unique_20250515100000.txt'), 'unique')
[System.IO.File]::WriteAllText((Join-Path $mergeSrc 'clash_20250515100001.txt'), 'merge source')
$mergeDst = Join-Path $archives '2025-05-15-txt'
[System.IO.Directory]::CreateDirectory($mergeDst) | Out-Null
[System.IO.File]::WriteAllText((Join-Path $mergeDst 'clash_20250515100001.txt'), 'merge dest')

[System.IO.Directory]::CreateDirectory((Join-Path $root '2026-09-23-txt')) | Out-Null
[System.IO.Directory]::CreateDirectory((Join-Path $root '2026-10-01-images')) | Out-Null
[System.IO.Directory]::CreateDirectory((Join-Path $root 'notes')) | Out-Null
[System.IO.Directory]::CreateDirectory((Join-Path $root '2025-02-30-images')) | Out-Null

$result = Move-CompletedClipboardDays $root ([datetime]'2026-09-23')
Assert ($result.moved -eq 2 -and $result.movedFolders -eq 1 -and $result.errors.Count -eq 3) ($result | ConvertTo-Json)
$moved = Join-Path $target '20250515123456.png'
Assert ([System.IO.File]::ReadAllText($moved) -eq 'original') 'Move contents'
Assert ([System.IO.File]::GetLastWriteTimeUtc($moved) -eq $before) 'Modified time'
$movedLegacy = Join-Path (Join-Path $archives '2025-05-14-images') '20250514111111.png'
Assert (-not [System.IO.Directory]::Exists($legacyDir)) 'Legacy source removed'
Assert ([System.IO.File]::ReadAllText($movedLegacy) -eq 'legacy') 'Legacy move contents'
Assert ([System.IO.File]::GetLastWriteTimeUtc($movedLegacy) -eq $legacyBefore) 'Legacy modified time'
Assert ([System.IO.File]::ReadAllText((Join-Path $mergeDst 'unique_20250515100000.txt')) -eq 'unique') 'Merge moved unique'
Assert ([System.IO.File]::ReadAllText((Join-Path $mergeSrc 'clash_20250515100001.txt')) -eq 'merge source') 'Merge collision source'
Assert ([System.IO.File]::ReadAllText((Join-Path $mergeDst 'clash_20250515100001.txt')) -eq 'merge dest') 'Merge collision dest'
Assert ([System.IO.File]::ReadAllText($collision) -eq 'source') 'Collision source'
Assert ([System.IO.File]::ReadAllText($collisionTarget) -eq 'destination') 'Collision destination'
Assert ([System.IO.File]::Exists($current)) 'Current day'
Assert ([System.IO.Directory]::Exists((Join-Path $root '2026-09-23-txt'))) 'Today dir kept'
Assert ([System.IO.Directory]::Exists((Join-Path $root '2026-10-01-images'))) 'Future dir kept'
Assert ([System.IO.Directory]::Exists((Join-Path $root 'notes'))) 'Unrelated dir kept'
Assert ([System.IO.Directory]::Exists((Join-Path $root '2025-02-30-images'))) 'Invalid date dir kept'
$rerun = Move-CompletedClipboardDays $root ([datetime]'2026-09-23')
Assert ($rerun.moved -eq 0 -and $rerun.movedFolders -eq 0) 'Rerun'
[System.IO.File]::Delete($collisionTarget)
[System.IO.File]::Delete((Join-Path $mergeDst 'clash_20250515100001.txt'))
$resumed = Move-CompletedClipboardDays $root ([datetime]'2026-09-23')
Assert ($resumed.moved -eq 2 -and $resumed.movedFolders -eq 1 -and $resumed.errors.Count -eq 1) ($resumed | ConvertTo-Json)
Assert (-not [System.IO.Directory]::Exists($mergeSrc)) 'Empty merged source dir removed'
$rollover = Move-CompletedClipboardDays $root ([datetime]'2026-09-24')
Assert ($rollover.moved -eq 1 -and $rollover.movedFolders -eq 1) ($rollover | ConvertTo-Json)
Assert ([System.IO.File]::Exists((Join-Path (Join-Path $archives '2026-09-23-txt') '20260923123456.txt'))) 'Rollover into archives'
[System.IO.Directory]::Delete($root, $true)

# Dry-run must not create archives/ or move files/folders.
$dryRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('clipboard-dry-ps-' + [guid]::NewGuid())
[System.IO.Directory]::CreateDirectory($dryRoot) | Out-Null
[System.IO.File]::WriteAllText((Join-Path $dryRoot '20250501000000.png'), 'dry')
[System.IO.Directory]::CreateDirectory((Join-Path $dryRoot '2025-05-02-images')) | Out-Null
$dryResult = Move-CompletedClipboardDays $dryRoot ([datetime]'2026-09-23') -PlanOnly
Assert ($dryResult.moved -eq 1 -and $dryResult.movedFolders -eq 1 -and $dryResult.errors.Count -eq 0) ($dryResult | ConvertTo-Json)
Assert (-not [System.IO.Directory]::Exists((Join-Path $dryRoot 'archives'))) 'Dry-run creates no archives dir'
[System.IO.Directory]::Delete($dryRoot, $true)

# Merge preserves unexpected subdirectories and does not delete non-empty source.
$nestedRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('clipboard-nested-ps-' + [guid]::NewGuid())
$nestedSrc = Join-Path $nestedRoot '2025-05-15-images'
[System.IO.Directory]::CreateDirectory((Join-Path $nestedSrc 'nested')) | Out-Null
[System.IO.File]::WriteAllText((Join-Path $nestedSrc '20250515000000.png'), 'ok')
$nestedDst = Join-Path (Join-Path $nestedRoot 'archives') '2025-05-15-images'
[System.IO.Directory]::CreateDirectory($nestedDst) | Out-Null
$nestedResult = Move-CompletedClipboardDays $nestedRoot ([datetime]'2026-09-23')
Assert ($nestedResult.moved -eq 1 -and $nestedResult.movedFolders -eq 0 -and $nestedResult.errors.Count -eq 1) ($nestedResult | ConvertTo-Json)
Assert ([System.IO.File]::Exists((Join-Path $nestedDst '20250515000000.png'))) 'Nested merge moves file'
Assert ([System.IO.Directory]::Exists((Join-Path $nestedSrc 'nested'))) 'Nested subdir preserved'
[System.IO.Directory]::Delete($nestedRoot, $true)

# Symlinked / junctioned archives/ and target day folders must be rejected without moving anything.
$symRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('clipboard-symarch-ps-' + [guid]::NewGuid())
$symOutside = Join-Path ([System.IO.Path]::GetTempPath()) ('clipboard-outside-ps-' + [guid]::NewGuid())
[System.IO.Directory]::CreateDirectory($symRoot) | Out-Null
[System.IO.Directory]::CreateDirectory($symOutside) | Out-Null
$linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
New-Item -ItemType $linkType -Path (Join-Path $symRoot 'archives') -Target $symOutside | Out-Null
[System.IO.File]::WriteAllText((Join-Path $symRoot '20250501000000.png'), 'stay')
[System.IO.Directory]::CreateDirectory((Join-Path $symRoot '2025-05-02-images')) | Out-Null
$symResult = Move-CompletedClipboardDays $symRoot ([datetime]'2026-09-23')
Assert ($symResult.moved -eq 0 -and $symResult.movedFolders -eq 0 -and $symResult.errors.Count -eq 2) ($symResult | ConvertTo-Json)
Assert ([System.IO.File]::Exists((Join-Path $symRoot '20250501000000.png'))) 'File stays when archives is link'
Assert ([System.IO.Directory]::Exists((Join-Path $symRoot '2025-05-02-images'))) 'Folder stays when archives is link'
[System.IO.Directory]::Delete((Join-Path $symRoot 'archives'))
[System.IO.Directory]::CreateDirectory((Join-Path $symRoot 'archives')) | Out-Null
New-Item -ItemType $linkType -Path (Join-Path (Join-Path $symRoot 'archives') '2025-05-02-images') -Target $symOutside | Out-Null
$symDayResult = Move-CompletedClipboardDays $symRoot ([datetime]'2026-09-23')
Assert ($symDayResult.moved -eq 1 -and $symDayResult.movedFolders -eq 0 -and $symDayResult.errors.Count -eq 1) ($symDayResult | ConvertTo-Json)
Assert ([System.IO.Directory]::Exists((Join-Path $symRoot '2025-05-02-images'))) 'Folder stays when archive target is link'
[System.IO.Directory]::Delete((Join-Path (Join-Path $symRoot 'archives') '2025-05-02-images'))
[System.IO.Directory]::Delete($symRoot, $true)
[System.IO.Directory]::Delete($symOutside, $true)

Write-Output "PASS PowerShell: $($cases.Count) policy cases, $($secretCases.Count) secret cases, archives/ moves, folder consolidation, merge, collisions, symlinks, metadata, resume, rollover, dry-run"
foreach ($psFile in 'SaveClipboardWatcher.ps1', 'ClipboardStorage.ps1', 'install-clipboard-watcher.ps1') {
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
