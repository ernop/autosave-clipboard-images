param(
    [string] $Root = 'C:\Screenshots',
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'

# Short clips, keys and passwords are not saved (SPEC.md). The same rule is in
# gnome/clipboard-saver/secrets.js and linux-x11/clipboard_storage.py, which
# must agree on tests/secret-cases.json.
function Test-ClipboardSecret {
    param([string] $Text)

    $word = $Text.Trim()
    # No clip this short is kept: typed passwords usually are. Characters, not UTF-16 units.
    if ($word.Length -le 36 -and $word.Length - [regex]::Matches($word, '[\uDC00-\uDFFF]').Count -le 18) { return $true }
    # Keys, tokens and credentials, anywhere in a clip. Every repetition has an upper bound,
    # as in secrets.js, where an unbounded run over a clip of tens of megabytes throws.
    $keys = @(
        '\bsk-[A-Za-z0-9_-]{20}',                                  # OpenAI, Anthropic
        '\b[rs]k_(?:live|test)_[A-Za-z0-9]{16}',                   # Stripe
        '\b(?:ghp|gho|ghs|ghu)_[A-Za-z0-9]{30}|github_pat_',       # GitHub
        '\bglpat-[A-Za-z0-9_-]{20}',                               # GitLab
        '\bnpm_[A-Za-z0-9]{36}\b|\bpypi-[A-Za-z0-9_-]{50}',        # npm, PyPI
        '\bAIza[0-9A-Za-z_-]{30}',                                 # Google API key
        '\bya29\.|(?:^|\s)1//[0-9A-Za-z_-]{20}',                   # Google OAuth
        '\bAKIA[0-9A-Z]{16}\b',                                    # AWS key ID
        '\bxox[abprs]-',                                           # Slack
        '\bSG\.[A-Za-z0-9_-]{16,64}\.[A-Za-z0-9_-]{16}',           # SendGrid
        '\bhf_[A-Za-z0-9]{30}',                                    # Hugging Face
        '(?:^|\s)K[0-9]{3}[A-Za-z0-9+/]{27}(?=\s|$)',              # B2 application key
        '\beyJ[A-Za-z0-9_-]{10,8192}\.[A-Za-z0-9_-]{10,8192}\.',   # JSON web token
        '-----BEGIN [A-Z ]{0,40}PRIVATE KEY',                      # private keys
        '\b0x[0-9a-fA-F]{64}\b|(?<![A-Za-z0-9])[5KL][1-9A-HJ-NP-Za-km-z]{50,51}(?![A-Za-z0-9])',  # wallet keys
        '(?:^|\s)[A-Za-z0-9+/]{40,4096}={1,2}(?=\s|$)',            # base64 keys
        '(?<![A-Za-z0-9+.-])[A-Za-z][A-Za-z0-9+.-]{0,31}://[^\s/:@]{1,256}:[^\s/@]{1,256}@',  # a password in a link
        '(?i)\b(?:bearer|basic)\s{1,8}[A-Za-z0-9._~+/=-]{16}',     # authorization headers
        # A secret's name and its value: password=..., "api_key": "...", SECRET_KEY = ...
        ('(?i)(?<![A-Za-z])(?:pass|password|passwd|passphrase|pwd|secret(?:[_ -]?key)?|token|api[_ -]?(?:key|secret|token)' +
         '|access[_ -]?(?:key|token)|private[_ -]?key|client[_ -]?secret|(?:auth|refresh|session)[_ -]?token)(?![A-Za-z])' +
         '\w{0,20}\W{0,3}[:=]\s{0,16}\S{4}'),
        '(?<=[a-z0-9])(?:Password|Passwd|Passphrase|Secret|Token)(?![a-z])\w{0,20}\W{0,3}[:=]\s{0,16}\S{4}')  # the same in camelCase: dbPassword, appSecret
    foreach ($key in $keys) {
        if ([regex]::IsMatch($word, $key)) { return $true }
    }
    # A password: one word mixing three or more kinds of character, unless it is
    # a link, path, email address or file name.
    if ([regex]::IsMatch($word, '\s|://|^www\.|[/\\]|^[^@\s]{1,64}@[^@\s]{1,255}\.[A-Za-z]{2,63}$|\.[A-Za-z]{2,4}$', 'IgnoreCase')) {
        return $false
    }
    $kinds = @('\p{Lu}', '\p{Ll}', '[0-9]', '[^\p{L}0-9]') | Where-Object { [regex]::IsMatch($word, $_) }
    return @($kinds).Count -ge 3
}

function Get-ClipboardArchiveFolder {
    param([string] $Name, [datetime] $Modified, [datetime] $Now)

    $savedImage = [regex]::Match($Name, '^\d{14}_[a-fA-F0-9]{64}\.([A-Za-z0-9.+-]+)$')
    $extension = [System.IO.Path]::GetExtension($Name).TrimStart('.').ToLowerInvariant()
    if ($savedImage.Success) { $extension = $savedImage.Groups[1].Value.ToLowerInvariant() }
    $images = @('png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'tif', 'tiff',
        'svg', 'svg+xml', 'avif', 'heic', 'heif', 'ico', 'x-icon',
        'vnd.microsoft.icon', 'x-bmp', 'x-ms-bmp')
    if ($extension -eq 'txt') { $kind = 'txt' }
    elseif ($savedImage.Success -or $extension -in $images) { $kind = 'images' }
    else { return $null }

    $stem = $Name.Substring(0, $Name.Length - $extension.Length - 1)
    $match = [regex]::Match($stem, '(?:^|_)(\d{4})(\d{2})(\d{2})_?(\d{2})(\d{2})(\d{2})(?:_[a-fA-F0-9]{64})?$')
    if (-not $match.Success) {
        $match = [regex]::Match($Name, '^Screenshot [Ff]rom (\d{4})-(\d{2})-(\d{2})')
    }
    $date = $Modified
    if ($match.Success) {
        $date = [datetime]::new([int]$match.Groups[1].Value,
            [int]$match.Groups[2].Value, [int]$match.Groups[3].Value)
    }
    if ($date.Date -ge $Now.Date) { return $null }
    return '{0}-{1}' -f $date.ToString('yyyy-MM-dd'), $kind
}

function Assert-ClipboardDirectory {
    param([string] $Path)

    [System.IO.Directory]::CreateDirectory($Path) | Out-Null
    $attributes = [System.IO.File]::GetAttributes($Path)
    if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -or
        -not ($attributes -band [System.IO.FileAttributes]::Directory)) {
        throw "Not a regular directory: $Path"
    }
}

function Move-CompletedClipboardDays {
    param([string] $Directory, [datetime] $Now = (Get-Date), [switch] $PlanOnly)

    Assert-ClipboardDirectory $Directory
    $result = @{ moved = 0; folders = @{}; errors = [System.Collections.Generic.List[string]]::new() }
    foreach ($path in [System.IO.Directory]::GetFiles($Directory)) {
        $file = [System.IO.FileInfo]::new($path)
        if ($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
        try {
            $folder = Get-ClipboardArchiveFolder $file.Name $file.LastWriteTime $Now
            if (-not $folder) { continue }
            $target = Join-Path $Directory $folder
            if (-not $PlanOnly) {
                Assert-ClipboardDirectory $target
                # Sibling directory, no junctions and no overwrite overload.
                [System.IO.File]::Move($file.FullName, (Join-Path $target $file.Name))
            }
            $result.moved++
            $result.folders[$folder]++
        }
        catch { $result.errors.Add(('{0}: {1}' -f $file.Name, $_.Exception.Message)) }
    }
    return $result
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        $result = Move-CompletedClipboardDays -Directory $Root -PlanOnly:$DryRun
        $result | ConvertTo-Json -Depth 4
        if ($result.errors.Count) { throw ($result.errors -join "`n") }
        if (-not $DryRun) {
            Add-Content -LiteralPath (Join-Path $Root 'watcher.log') -Encoding UTF8 -Value (
                '[{0}] Daily archive: moved {1} files' -f (Get-Date).ToString('s'), $result.moved)
        }
    }
    catch {
        $message = "Daily archive incomplete; failed moves retain their source files.`n$($_.Exception.Message)"
        [Console]::Error.WriteLine($message)
        if (-not $DryRun) {
            Add-Content -LiteralPath (Join-Path $Root 'watcher.log') -Encoding UTF8 -Value $message
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.MessageBox]::Show($message, 'Clipboard archive failed') | Out-Null
        }
        exit 1
    }
}
