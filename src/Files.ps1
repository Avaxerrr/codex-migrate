Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
Add-Type -Path @("$PSScriptRoot\ProjectStore.cs","$PSScriptRoot\Migration.cs") -ReferencedAssemblies System.Web.Extensions,System.Core
$script:layout = '.codex-global-state.sqlite'
$script:coreTrees = @('sessions','archived_sessions','attachments','generated_images','turn-diff-snapshots',
 'rollout-migrations','memories','memories_v2','skills','prompts','visualizations','agents','pets')
$script:reviewTrees = @('config','profiles','rules','worktrees','plugins','hooks','automations','environments','.chatgpt-projects')
$script:dbPattern = '^(thread_history|turn_metadata|goals|memories)_\d+\.sqlite(-wal|-journal)?$'
$script:statePattern = '^state_\d+\.sqlite$'

function Assert-Closed {
    $running = @(Get-Process -Name Codex,ChatGPT,codex-app,codex-app-server -ErrorAction SilentlyContinue)
    if ($running.Count) { throw 'Quit ChatGPT and Codex, including the tray, CLI and editor extensions. No processes were closed.' }
}
function Confirm-Word($word) {
    if ((Read-Host "Type $word to continue or press Enter to cancel") -cne $word) { throw 'Cancelled.' }
}
function New-Token { [guid]::NewGuid().ToString('N').Substring(0,12) }
function New-Folder($path) {
    if (Test-Path -LiteralPath $path) { throw "Already exists: $path" }
    [void][IO.Directory]::CreateDirectory($path)
}
function Get-Canonical($path) {
    if ($path -notmatch '^[A-Za-z]:\\' -or $path.Substring(2).Contains(':')) { throw "Use a local Windows path: $path" }
    [IO.Path]::GetFullPath($path).TrimEnd('\')
}
function Test-Under($path,$root) {
    $path -eq $root -or $path.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)
}
function Assert-Separate($a,$b) {
    if ((Test-Under $a $b) -or (Test-Under $b $a)) { throw "Overlapping folders: $a and $b" }
}
function Assert-PlainPath([string]$path) {
    while ($path -and $path.Length -gt 3) {
        if (Test-Path -LiteralPath $path) {
            if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Linked folder or file: $path"
            }
        }
        $path = [IO.Path]::GetDirectoryName($path)
    }
}
function Assert-Relative([string]$name) {
    if (!$name -or $name -match '[\x00-\x1f/:*?"<>|]' -or $name -match '(^|\\)(\\|$)' -or
        $name -match '[. ](\\|$)' -or $name -match '(^|\\)(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|\\|$)') {
        throw "Invalid relative path: $name"
    }
}
function Get-Area([string]$name) {
    Assert-Relative $name
    $parts = $name.Split('\')
    $first = $parts[0]
    if ($name -match '^(skills\\\.system|plugins\\(cache|\.appserver|\.plugin-appserver|\.remote-plugin-install-staging))(\\|$)') {return 'Skip'}
    if ($first -eq 'user-skills' -and $parts.Length -gt 1) {return 'user-skills'}
    if ($first -eq 'projects' -and $parts.Length -gt 1) {return 'projects'}
    if ($parts.Length -eq 1) {
        if ($name -match $statePattern -or $name -match $dbPattern -or
            $name -in @($layout,'AGENTS.md','AGENTS.override.md','session_index.jsonl','history.jsonl')) {return 'data'}
        if ($name -match '^(.*\.)?config\.toml$' -or $name -in @('hooks.json','scheduled-tasks.jsonl')) {return 'Review'}
    } else {
        if ($first -in $coreTrees) {return 'data'}
        if ($first -in $reviewTrees) {return 'Review'}
    }
    'Skip'
}
function Get-LongPath([string]$path) {
    if ($path.Length -ge 240 -and $path -match '^[a-z]:\\') {return '\\?\'+$path}
    $path
}
function Get-Hash([string]$path) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $stream = [IO.File]::OpenRead((Get-LongPath $path))
        try { [BitConverter]::ToString($hash.ComputeHash($stream)).Replace('-','') }
        finally { $stream.Dispose() }
    } finally { $hash.Dispose() }
}
function Copy-Verified($source,$destination,$digest) {
    [void][IO.Directory]::CreateDirectory((Get-LongPath ([IO.Path]::GetDirectoryName($destination))))
    [IO.File]::Copy((Get-LongPath $source),(Get-LongPath $destination),$false)
    if ((Get-Hash $destination) -ne $digest) {throw "Copy differs: $source"}
}
function Get-Payload($bundle,$name) {
    $area = Get-Area $name
    if ($area -in @('data','Review')) {return [IO.Path]::Combine($bundle,$area,$name)}
    if ($area -in @('projects','user-skills')) {return [IO.Path]::Combine($bundle,$name)}
    throw "Unsupported entry: $name"
}
function Read-Manifest([string]$bundle) {
    $file = Join-Path $bundle 'verified.json'
    Assert-PlainPath $file
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) {throw "Select the backup folder containing verified.json. Checked $bundle"}
    $record = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($record.Version -notin 5,6 -or $record.OriginalHome -notmatch '^[a-z]:\\Users\\[^\\/:*?"<>|]+\\\.codex$' -or
        (Get-Canonical $record.OriginalHome) -ne $record.OriginalHome -or !$record.Files.Count) {throw 'Unsupported manifest or original profile.'}
    Assert-Relative $record.OriginalHome.Substring(3)
    $seen = @{}
    $hasChats = $false
    foreach ($entry in $record.Files) {
        $name = [string]$entry.Path
        $area = Get-Area $name
        if ($area -eq 'Skip' -or $entry.SHA256 -notmatch '^[A-F0-9]{64}$' -or $seen.ContainsKey($name)) {
            throw "Unsupported, duplicate or malformed entry: $name"
        }
        if ($area -eq 'projects') {
            if ($record.Version -ne 6) {throw 'Unexpected project payload.'}
            Assert-ProjectRelative $name.Substring(9)
        }
        if ($name -match '^(sessions|archived_sessions)\\|^thread_history_\d+\.sqlite$') { $hasChats = $true }
        $seen[$name]=$true
    }
    if (!$hasChats) {throw 'No session files or thread history database.'}
    $record
}
function Format-Size([long]$bytes) {
    if ($bytes -ge 1GB) {return ('{0:N2} GiB' -f ($bytes/1GB))}
    if ($bytes -ge 1MB) {return ('{0:N1} MiB' -f ($bytes/1MB))}
    if ($bytes -ge 1KB) {return ('{0:N1} KiB' -f ($bytes/1KB))}
    "$bytes B"
}
function New-Meter($label,$count,[long]$total=0) {
    @{Label=$label;Count=$count;Total=$total;Bytes=[long]0;Number=0;Last=-3;Clock=[Diagnostics.Stopwatch]::StartNew()}
}
function Update-Meter($meter,[long]$bytes) {
    $meter.Number++
    $meter.Bytes+=$bytes
    $time=$meter.Clock.Elapsed.TotalSeconds
    if ($meter.Number -lt $meter.Count -and ($time-$meter.Last) -lt 2) {return}
    $meter.Last=$time
    $ratio=$meter.Number / $meter.Count
    $details=Format-Size $meter.Bytes
    if ($meter.Total -gt 0) {
        $ratio=[Math]::Min(1.0,($meter.Bytes/[double]$meter.Total))
        $details+=' / '+(Format-Size $meter.Total)
    }
    if ($ratio -gt 0 -and $ratio -lt 1 -and $time -ge 2) {
        $details+=' | about '+[Math]::Ceiling($time*(1-$ratio)/$ratio)+'s left'
    }
    Write-Host ('{0}  {1,3}%  {2}/{3} files  |  {4}' -f $meter.Label,[Math]::Floor(100*$ratio),$meter.Number,$meter.Count,$details)
}
function Test-Payload($bundle,$record) {
    $bytes=[long]0
    $meter=New-Meter 'Checking' $record.Files.Count
    foreach ($entry in $record.Files) {
        $file=Get-Payload $bundle $entry.Path
        Assert-PlainPath $file
        if ((Get-Hash $file) -ne $entry.SHA256) {throw "Checksum mismatch: $($entry.Path)"}
        $length=([IO.FileInfo]::new((Get-LongPath $file))).Length
        $entry | Add-Member -MemberType NoteProperty -Name VerifiedBytes -Value $length -Force
        Update-Meter $meter $length
        if ((Get-Area $entry.Path) -eq 'data') { $bytes+=$length }
    }
    Write-Host "VERIFIED - $($meter.Number) files match the manifest." -ForegroundColor Green
    $bytes
}
function Assert-ProjectRelative([string]$name) {
    Assert-Relative $name
    if ($name -match '^(AppData|Desktop\.ini|\..*|Start Menu|Recent|SendTo|Templates|Cookies)(\\|$)' -or
        $name -match '^(Documents|Downloads|Desktop|Pictures|Videos|Music|OneDrive)$' -or
        $name -match '(^|\\)(\.ssh|\.aws|\.gnupg|\.azure|\.kube|\.codex\\auth\.json)(\\|$)') {
        throw "Protected path: $name"
    }
}
