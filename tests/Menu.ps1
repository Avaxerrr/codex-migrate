# End-to-end menu test. Use a clean Sandbox with the desktop app closed.
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot -Parent
. "$repo\src\Files.ps1"
Assert-Closed
$base=Join-Path ([IO.Path]::GetTempPath()) ('menu-test-'+(New-Token))
$backup=Join-Path $base 'saved'
$letter=90..70 | ForEach-Object {([char]$_).ToString()+':'} | Where-Object {!(Test-Path "$_\")} | Select-Object -First 1
if(!$letter){throw 'No available test drive'}
New-Folder $base
subst.exe $letter $base
if($LASTEXITCODE){throw 'Could not create temporary drive'}
function Write-Sample($path,$text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path,$text)
}
function Require($ok,$label){if(!$ok){throw "Menu test failed: $label"}}
function Run-Menu($keys){
    $lines=$keys | & powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File "$repo\Migrate.ps1" -Bundle $backup
    Require ($LASTEXITCODE -eq 0) 'menu exit code'
    $lines -join [Environment]::NewLine
}
$before=$env:USERPROFILE
try{
    $env:USERPROFILE="$letter\Users\Demo"
    $target="$env:USERPROFILE\.codex"
    Write-Sample "$target\sentinel" 'keep'
    $names=@('sessions\one.jsonl','memories\one.md','user-skills\example\SKILL.md','projects\Documents\Demo\example.txt',
        'worktrees\demo\pending.txt','config.toml')
    $entries=foreach($name in $names){
        $file=Get-Payload $backup $name
        Write-Sample $file 'synthetic'
        [pscustomobject]@{Path=$name;SHA256=(Get-Hash $file)}
    }
    $manifest="$backup\verified.json"
    @{Version=6;Date='test';OriginalHome="$letter\Users\Before\.codex";Files=$entries;ProjectRoots=@('Documents\Demo')} |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifest -Encoding UTF8
    $text=Run-Menu @('','?','4','0','3','0','5','8','2','0')
    Require ($text -match 'Cancelled.' -and $text -match 'STOPPED' -and $text -match 'manifest entries' -and
        $text -match 'VERIFIED - 6 files' -and ([regex]::Matches($text,'CODEX MIGRATE')).Count -ge 8) 'loop on success, Enter, cancel and error'
    Require (Test-Path "$target\sentinel") 'cancel changed profile'

    # Simulate a power loss, including an unexpected file and a damaged cache entry.
    $staging="$env:USERPROFILE\Codex-staging-000000000001"
    Write-Sample "$staging\source.sha256" (Get-Hash $manifest)
    Write-Sample "$staging\profile\sessions\one.jsonl" 'synthetic'
    Write-Sample "$staging\profile\memories\one.md" 'partial'
    Write-Sample "$staging\profile\unexpected.txt" 'excluded'
    $text=Run-Menu @('3','','RESTORE','8','0')
    Require ($text -match 'Files reused: 1' -and $text -match 'RESTORED' -and $text -notmatch 'STOPPED') "resume: $text"
    Require ((Get-Content "$target\memories\one.md") -eq 'synthetic') 'corrupt cache used'
    Require (!(Test-Path "$target\unexpected.txt")) 'extra cache file used'
    Require (Test-Path "$env:USERPROFILE\Documents\Demo\example.txt") 'project missing'
    Require (Test-Path "$env:USERPROFILE\.agents\skills\example\SKILL.md") 'personal skill missing'
    Require (!(Test-Path "$target\worktrees") -and !(Test-Path "$target\config.toml")) 'optional files activated'
    $text=Run-Menu @('3','C','3','8','9','','RESTORE','4','3','0')
    Require ($text -match 'RESTORED' -and $text -match 'Existing folders kept: 2' -and $text -notmatch 'STOPPED') "custom restore: $text"
    Require (!(Test-Path "$target\memories") -and (Test-Path "$target\worktrees\demo\pending.txt")) 'custom selection'
    $exports=@(Get-ChildItem -LiteralPath $env:USERPROFILE -Filter 'Codex-review-*' -Directory)
    Require ($exports.Count -eq 1 -and (Test-Path (Join-Path $exports[0].FullName 'config.toml')) -and !(Test-Path "$target\config.toml")) 'review isolation'
    $launcher=@('4','0','0') | & "$repo\Start.cmd"
    Require ($LASTEXITCODE -eq 0 -and @($launcher|Where-Object {$_ -like '*CODEX MIGRATE*'}).Count -eq 2) 'Start.cmd exit'
    Write-Host 'PASS: persistent menu, automatic verification, selection, interrupted restore and safe defaults'
}finally{
    $env:USERPROFILE=$before
    subst.exe $letter /D
    if([IO.Path]::GetDirectoryName($base) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($base) -match '^menu-test-[a-f0-9]{12}$'){
        Remove-Item -LiteralPath $base -Recurse -Force
    }
}
