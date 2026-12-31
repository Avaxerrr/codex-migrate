# Run in Windows PowerShell 5.1. All file operations use a temporary drive.
$ErrorActionPreference='Stop'
. "$PSScriptRoot\..\src\Files.ps1"
. "$PSScriptRoot\..\src\Backup.ps1"
. "$PSScriptRoot\..\src\Restore.ps1"
function Assert-Closed {}
function Confirm-Word($word) {}
function Assert-Test($ok,$why){if(!$ok){throw "FAIL: $why"}}
function Assert-Fails([scriptblock]$run,[string]$pattern){
    try {& $run} catch {
        if($_.Exception.Message -match $pattern){return}
        throw
    }
    throw "Expected failure: $pattern"
}
function Set-Fixture($path,$text){
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path,$text)
}
function Invoke-FixtureSql($file,$sql,[string[]]$values=@()){
    $options=[Reflection.BindingFlags]'Instance,NonPublic'
    $conn=[ProjectStore].GetConstructors($options)[0].Invoke(@($file,$true))
    try{
        $argsSql=New-Object object[] 2
        $argsSql[0]=$sql
        $argsSql[1]=$values
        $rows=[ProjectStore].GetMethod('Q',$options).Invoke($conn,$argsSql)
        foreach($row in $rows){$row[0]}
    }finally{$conn.Dispose()}
}
$temp=Join-Path ([IO.Path]::GetTempPath()) ('migration-test-'+(New-Token))
New-Folder $temp
$letter=90..70 | ForEach-Object {([char]$_).ToString()+':'} | Where-Object {!(Test-Path "$_\")} | Select-Object -First 1
if(!$letter){throw 'No available test drive'}
subst.exe $letter $temp
if($LASTEXITCODE){throw 'subst failed'}
try{
    $old="$letter\Users\Sample A"
    $new="$letter\Users\Sample B"
    $from="$old\.codex"
    $to="$new\.codex"
    $out="$letter\backup"
    Set-Fixture "$from\sessions\one.jsonl" '{"example":true}'
    Set-Fixture "$from\archived_sessions\two.jsonl.zst" 'opaque archive'
    Set-Fixture "$from\auth.json" 'excluded'
    Set-Fixture "$from\skills\.system\ignored\SKILL.md" 'excluded'
    Set-Fixture "$from\config.toml" 'inactive'
    Set-Fixture "$from\worktrees\sample\edited.txt" 'worktree'
    Set-Fixture "$from\memories\memo.md" 'memory'
    Set-Fixture "$old\.agents\skills\demo\SKILL.md" 'test'
    Set-Fixture "$old\Documents\Example\.git\HEAD" 'synthetic'
    Set-Fixture "$old\Documents\Example\file.txt" 'source'
    Set-Fixture "$to\existing-profile.txt" 'keep me'
    $state="$from\state_1.sqlite"
    Invoke-FixtureSql $state 'CREATE TABLE threads(id TEXT, cwd TEXT, rollout_path TEXT, sandbox_policy TEXT, title TEXT)'
    Invoke-FixtureSql $state 'INSERT INTO threads VALUES(?,?,?,?,?)' @('one',"\\?\$old\Documents\Example","$from\sessions\one.jsonl",('{"dir":"'+$old.Replace('\','\\')+'\\Documents"}'),$old)
    Invoke-FixtureSql $state 'CREATE TABLE project_roots(path TEXT)'
    Invoke-FixtureSql $state 'INSERT INTO project_roots VALUES(?)' @("$old\Documents\Example")
    Invoke-FixtureSql $state 'CREATE TABLE remote_control_enrollments(id INTEGER)'
    Invoke-FixtureSql $state 'INSERT INTO remote_control_enrollments VALUES(1)'
    Invoke-FixtureSql $state 'PRAGMA journal_mode=WAL' | Out-Null
    $settings="$from\$layout"
    Invoke-FixtureSql $settings 'CREATE TABLE settings(scope TEXT,key TEXT,value TEXT,PRIMARY KEY(scope,key))'
    $insert='INSERT INTO settings VALUES(?,?,?)'
    Invoke-FixtureSql $settings $insert @('global','pinned-thread-ids','["one"]')
    $sections='{"example":{"sections":[{"title":"Group","projectIds":["a"]}]}}'
    Invoke-FixtureSql $settings $insert @('atom','sidebar-custom-sections-v3',$sections)
    Invoke-FixtureSql $settings $insert @('global','local-projects',('{"a":{"rootPaths":["'+$old.Replace('\','\\')+'\\Documents\\Example"]}}'))
    Invoke-FixtureSql $settings $insert @('global','unrelated','excluded')
    Save-Profile $from $from $out $true $true
    Assert-Test (!(Test-Path "$out\data\auth.json")) 'auth should be excluded'
    Assert-Test (!(Test-Path "$out\data\skills\.system")) 'system skills should be excluded'
    Assert-Test (Test-Path "$out\Review\worktrees\sample\edited.txt") 'worktree archive'
    Restore-Backup $out $to Verify
    $session="$out\data\sessions\one.jsonl"
    $original=[IO.File]::ReadAllBytes($session)
    Set-Fixture $session 'damaged'
    Assert-Fails {Restore-Backup $out $to Restore} 'checksum'
    Assert-Test (Test-Path "$to\existing-profile.txt") 'changed active profile after failed verification'
    [IO.File]::WriteAllBytes($session,$original)
    Restore-Backup $out $to Restore
    $newdb="$to\state_1.sqlite"
    Assert-Test ((Invoke-FixtureSql $newdb 'SELECT cwd FROM threads') -eq "\\?\$new\Documents\Example") 'working directory'
    Assert-Test ((Invoke-FixtureSql $newdb 'SELECT title FROM threads') -eq $old) 'message text changed'
    Assert-Test ((Invoke-FixtureSql $newdb 'SELECT path FROM project_roots') -eq "$new\Documents\Example") 'project root'
    Assert-Test ((Invoke-FixtureSql $newdb 'SELECT count(*) FROM remote_control_enrollments') -eq '0') 'device state'
    Assert-Test (!(Test-Path "$to\config.toml")) 'configuration must stay inactive'
    Assert-Test (Test-Path "$to\memories\memo.md") 'missing memory'
    $side="$to\$layout"
    Assert-Test ((Invoke-FixtureSql $side "SELECT count(*) FROM settings WHERE key='unrelated'") -eq '0') 'unrelated setting copied'
    Invoke-FixtureSql $side "DELETE FROM settings WHERE key='pinned-thread-ids'"
    Invoke-FixtureSql $side "DELETE FROM settings WHERE key='sidebar-custom-sections-v3'"
    Restore-Backup $out $to Sidebar
    Assert-Test ((Invoke-FixtureSql $side "SELECT value FROM settings WHERE key='sidebar-custom-sections-v3'") -eq $sections) 'section membership reapply'
    $snapshot=@(Get-ChildItem -LiteralPath $new -File -Filter 'Codex-sidebar-before-*.sqlite')
    Assert-Test ($snapshot.Count -eq 1) 'previous sidebar snapshot'
    Assert-Test ((Invoke-FixtureSql $snapshot[0].FullName "SELECT count(*) FROM settings WHERE key='pinned-thread-ids'") -eq '0') 'snapshot should have pre-repair state'
    Assert-Test ((Invoke-FixtureSql $side "SELECT value FROM settings WHERE key='pinned-thread-ids'") -eq '["one"]') 'pin reapply'
    $local=Invoke-FixtureSql $side "SELECT value FROM settings WHERE key='local-projects'" | ConvertFrom-Json
    Assert-Test ($local.a.rootPaths[0] -eq "$new\Documents\Example") 'sidebar remap'
    Restore-Backup $out $to Projects
    Assert-Test (Test-Path "$new\Documents\Example\.git\HEAD") 'Git metadata'
    Set-Fixture "$new\Documents\Example\file.txt" 'existing'
    Restore-Backup $out $to Projects
    Assert-Test ((Get-Content "$new\Documents\Example\file.txt") -eq 'existing') 'overwrote project'
    Restore-Backup $out $to Skills
    Assert-Test (Test-Path "$new\.agents\skills\demo\SKILL.md") 'personal skill'
    Restore-Backup $out $to Worktrees
    Assert-Test (Test-Path "$to\worktrees\sample\edited.txt") 'worktree files'
    Assert-Fails { Restore-Backup $out $to Worktrees } 'Existing'
    # Hold a real Windows file lock while testing rollback after an activation failure.
    $blocked="$new\blocked"
    Set-Fixture "$blocked\file.txt" 'in use'
    $handle=[IO.File]::OpenRead("$blocked\file.txt")
    try {
        Assert-Fails {Install-Profile $blocked $to} 'Cannot rename'
        Assert-Test (Test-Path $newdb) 'failure did not return profile'
    } finally {$handle.Dispose()}
    $prior=Get-ChildItem -LiteralPath $new -Directory -Filter 'Codex-previous-*' | Select-Object -First 1
    Undo-Profile $to $prior.FullName
    Assert-Test (Test-Path "$to\existing-profile.txt") 'rollback'
    $legacy=Read-Manifest $out
    $legacy.Version=5
    $legacy.Files=@($legacy.Files|Where-Object {$_.Path -notlike 'projects\*'})
    $legacy | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath "$out\verified.json" -Encoding UTF8
    Restore-Backup $out $to Verify
    Assert-Fails {Restore-Backup $out $to Projects} 'older backup'
    foreach($bad in '..\file','sessions\..\auth.json','C:\windows','\unc','foo:stream','a\CON.txt','a.\b'){
        Assert-Fails {Assert-Relative $bad} 'Invalid relative path'
    }
    Assert-Fails {Assert-ProjectRelative 'AppData\Roaming\Test'} 'Protected'
    Write-Host 'PASS: synthetic Windows migration' -ForegroundColor Green
}finally{
    subst.exe $letter /D
    if($temp -and ([IO.Path]::GetDirectoryName($temp) -eq [IO.Path]::GetTempPath().TrimEnd('\')) -and
        ([IO.Path]::GetFileName($temp) -match '^migration-test-[0-9a-f]{12}$')){
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}
