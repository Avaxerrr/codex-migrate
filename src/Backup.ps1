function Add-InventoryNote([string]$line) {
    if ($notes.Add($line)) {Write-Warning $line}
}
function Get-Tree($path,$prefix) {
    foreach($item in Get-ChildItem -LiteralPath (Get-LongPath $path) -Force) {
        $name = $prefix + $item.Name
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Add-InventoryNote "Skipped link or cloud placeholder: $name"
            continue
        }
        if ($name -match '^(skills\\\.system|plugins\\(cache|\.appserver|\.plugin-appserver|\.remote-plugin-install-staging))(\\|$)') {continue}
        if ($name -like 'projects\*') {
            try {Assert-ProjectRelative $name.Substring(9)} catch {Add-InventoryNote "Skipped $name"; continue}
        }
        if ($item.PSIsContainer) {Get-Tree ([IO.Path]::Combine($path,$item.Name)) ($name+'\')}
        else {New-SourceItem $name ([IO.Path]::Combine($path,$item.Name)) $item}
    }
}
function New-SourceItem($name,$path,$item) {
    [pscustomobject]@{Name=$name; Source=$path; Size=$item.Length; Time=$item.LastWriteTimeUtc.Ticks}
}
function Get-Sources($source,$full,$roots) {
    $base = [IO.Path]::GetDirectoryName($source)
    foreach($item in Get-ChildItem -LiteralPath $source -Force) {
        $name=$item.Name
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){Add-InventoryNote "Skipped link or cloud placeholder: $name";continue}
        if ($item.PSIsContainer) {
            if ($name -in $coreTrees -or ($full -and $name -in $reviewTrees)) {Get-Tree $item.FullName ($name+'\')}
        } elseif ($name -match '^(state_\d+\.sqlite|\.codex-global-state\.sqlite)(-journal|-wal)?$|^\.codex-global-state\.json$') {
            if ($name -match '-wal$' -and !$item.Length) {continue}
            New-SourceItem $name $item.FullName $item
        } elseif ($name -ne 'scheduled-tasks.jsonl' -and ((Get-Area $name) -eq 'data' -or ($full -and (Get-Area $name) -eq 'Review'))) {
            New-SourceItem $name $item.FullName $item
        }
    }
    $personal=Join-Path $base '.agents\skills'
    if (Test-Path -LiteralPath $personal -PathType Container) {
        Assert-PlainPath $personal
        Get-Tree $personal 'user-skills\'
    }
    if ($full) {
        foreach($suffix in @('','-wal','-journal')){
            $name='sqlite\codex.db'+$suffix
            $task=Join-Path $source $name
            if (Test-Path -LiteralPath $task -PathType Leaf) {
                Assert-PlainPath $task
                $info=Get-Item -LiteralPath $task -Force
                if ($suffix -ne '-wal' -or $info.Length) {New-SourceItem $name $task $info}
            }
        }
    }
    foreach ($root in $roots) {
        $path=Join-Path $base $root
        Assert-PlainPath $path
        Get-Tree $path ('projects\'+$root+'\')
    }
}
function Get-RootList($source,$original) {
    $paths = @{}
    $profile = [IO.Path]::GetDirectoryName($original)
    $base = [IO.Path]::GetDirectoryName($source)
    $dbs=Get-ChildItem -LiteralPath $source -File -Force | Where-Object {$_.Name -eq $layout -or $_.Name -match $statePattern}
    foreach ($db in $dbs) {
        Assert-PlainPath $db.FullName
        foreach($path in [ProjectStore]::Roots($db.FullName)) {
            try {
                $normalized = Get-Canonical ($path -replace '^\\\\\?\\','')
                if (!(Test-Under $normalized $profile) -or $normalized -eq $profile) {throw 'Outside profile'}
                $relative=$normalized.Substring($profile.Length+1)
                Assert-ProjectRelative $relative
                $local=Join-Path $base $relative
                Assert-PlainPath $local
                if (!(Test-Path -LiteralPath $local -PathType Container)) {throw 'Missing folder'}
                $paths[$relative]=$true
            } catch {Add-InventoryNote "Project needs separate backup: $path ($($_.Exception.Message))"}
        }
    }
    $selected=@()
    foreach ($candidate in ($paths.Keys | Sort-Object Length)) {
        $nested=$false
        foreach ($parent in $selected) {if (Test-Under $candidate $parent){$nested=$true;break}}
        if (!$nested) { $selected+=$candidate }
    }
    $selected
}
function Save-Profile($source,$original,$destination,[bool]$full,[bool]$projects) {
    Assert-Closed
    $source=Get-Canonical $source
    $destination=Get-Canonical $destination
    if ($source -notmatch '^[a-z]:\\Users\\[^\\]+\\\.codex$' -or $original -notmatch '^[a-z]:\\Users\\[^\\]+\\\.codex$') {
        throw 'Choose the .codex folder under a standard Windows user profile.'
    }
    $base=[IO.Path]::GetDirectoryName($source)
    if ($destination.Length -lt 4) {throw 'Choose a new folder name for the backup.'}
    Assert-PlainPath $source
    Assert-PlainPath $destination
    Assert-Separate $source $destination
    Assert-Separate (Join-Path $base '.agents\skills') $destination
    $notes=[Collections.Generic.HashSet[string]]::new()
    $config=Join-Path $source 'config.toml'
    if(Test-Path -LiteralPath $config){
        Assert-PlainPath $config
        if(Select-String -LiteralPath $config -Pattern '^\s*sqlite_home\s*=' -Quiet){throw 'Separate sqlite_home detected. Preserve this custom location separately.'}
    }
    $available=@(Get-RootList $source $original)
    foreach($root in $available){Assert-Separate (Join-Path $base $root) $destination}
    $roots=@()
    if($projects){
        $roots=$available
        Write-Host 'Included project folders. Review every path before confirming.'
        foreach($root in $roots){
            $path=Join-Path $base $root
            Assert-Separate $path $destination
            Write-Host "  $path"
        }
        if (!$roots.Count) {Add-InventoryNote 'No eligible project folders found.'}
    } elseif($available.Count) {Add-InventoryNote "Project files excluded. $($available.Count) project roots detected."}
    $before=@(Get-Sources $source $full $roots)
    if (!($before | Where-Object {$_.Name -match '^(sessions|archived_sessions)\\|^thread_history_\d+\.sqlite$'})) {throw 'No chat data found.'}
    $size=($before|Measure-Object -Property Size -Sum).Sum
    Write-Host "From $source"
    Write-Host "To   $destination"
    Write-Host ("Estimated {0:N2} GiB. The private backup is unencrypted. It may contain tokens, code, .env files and Git history." -f ($size/1GB))
    if ($destination[0] -eq $source[0]) { Write-Warning 'Same volume. Make a separate copy on another disk before reinstalling.' }
    if(([IO.DriveInfo]::new($destination.Substring(0,3))).AvailableFreeSpace -lt ($size+64MB)){throw 'Insufficient space.'}
    Confirm-Word COPY
    Assert-Closed
    New-Folder $destination
    $data=Join-Path $destination 'data'
    New-Folder $data
    $files=[Collections.Generic.List[object]]::new()
    $watched=@{}
    $i=0
    foreach($entry in $before){
        $name=$entry.Name
        $i++
        if($i%100 -eq 0 -or $i -eq 1 -or $i -eq $before.Count){Write-Host "Saving $i of $($before.Count)"}
        if($name -match '^(\.codex-global-state\.(sqlite|json)|state_\d+\.sqlite|sqlite\\codex\.db)(-wal|-journal)?$'){
            $watched[$entry.Source]=Get-Hash $entry.Source
            if($name -notmatch $statePattern){continue}
        }
        $out=Get-Payload $destination $name
        if ($name -match $statePattern) {
            [ProjectStore]::SnapshotState($entry.Source,$out)
            $digest=Get-Hash $out
        } else {
            $digest=Get-Hash $entry.Source
            Copy-Verified $entry.Source $out $digest
        }
        $files.Add([pscustomobject]@{Path=$name;SHA256=$digest})
    }
    if($watched.ContainsKey((Join-Path $source $layout)) -or $watched.ContainsKey((Join-Path $source '.codex-global-state.json'))){
        $out=Join-Path $data $layout
        Write-Host ([ProjectStore]::Export($source,$out))
        $files.Add([pscustomobject]@{Path=$layout;SHA256=(Get-Hash $out)})
    }else{Add-InventoryNote 'No sidebar settings available.'}
    $tasks=Join-Path $source 'sqlite\codex.db'
    if($full -and $watched.ContainsKey($tasks)){
        $rows=[ProjectStore]::Scheduled($tasks)
        if($rows.Count){
            $out=Get-Payload $destination 'scheduled-tasks.jsonl'
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($out))
            $rows|Set-Content -LiteralPath $out -Encoding UTF8
            $files.Add([pscustomobject]@{Path='scheduled-tasks.jsonl';SHA256=(Get-Hash $out)})
        }
    }
    Assert-Closed
    foreach($path in $watched.Keys){if((Get-Hash $path) -ne $watched[$path]){throw "Database changed: $path"}}
    $after=@(Get-Sources $source $full $roots)
    $diff=@(Compare-Object $before $after -Property Name,Size,Time)
    if($diff.Count){throw "Source changed during backup: $($diff[0].Name). Keep the original. Retry after closing writers."}
    $inventory=@('Private backup inventory', "Files: $($files.Count)", "Project folders included: $($roots.Count)") + $roots + @($notes)
    $inventory | Set-Content -LiteralPath (Join-Path $destination 'Inventory.txt') -Encoding UTF8
    $record=[pscustomobject]@{Version=6;OriginalHome=$original;Date=(Get-Date).ToString('o');ProjectRoots=$roots;Files=$files.ToArray()}
    [void](Test-Payload $destination $record)
    $pending=Join-Path $destination 'manifest.partial'
    $record | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $pending -Encoding UTF8
    [IO.File]::Move($pending,(Join-Path $destination 'verified.json'))
    Write-Host "Backup ready: $destination. Read Inventory.txt for exclusions." -ForegroundColor Green
}
