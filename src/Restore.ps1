function Move-Folder($source,$destination) {
    for($i=0;$i -le 15;$i++) {
        if(Test-Path -LiteralPath $destination){throw "Destination already exists: $destination"}
        try { [IO.Directory]::Move($source,$destination); return }
        catch {
            $code=$_.Exception.GetBaseException().HResult -band 65535
            if ($i -eq 15 -or $code -notin 5,32,33) {
                throw "Cannot rename $source to $destination (Windows error $code). Close programs using the folder and retry."
            }
            if(!$i){Write-Warning "Waiting up to 15 seconds for Windows to release $source"}
            Start-Sleep -Seconds 1
        }
    }
}
function Install-Profile($stage,$target) {
    Assert-Closed
    Assert-PlainPath $stage
    Assert-PlainPath $target
    $previous=Join-Path ([IO.Path]::GetDirectoryName($target)) ('Codex-previous-'+(Get-Date -Format yyyyMMdd-HHmmss)+'-'+(New-Token))
    $exists=Test-Path -LiteralPath $target
    if($exists){
        Move-Folder $target $previous
        Write-Host "Previous profile saved at $previous"
    }
    try{
        Assert-Closed
        Move-Folder $stage $target
    }catch{
        $message=$_.Exception.Message
        if($exists -and !(Test-Path -LiteralPath $target)){
            Move-Folder $previous $target
            Write-Host 'Previous profile returned to its original location.'
        }
        throw $message
    }
}
function Assert-SameHistory($bundle,$record,$target) {
    $states=@($record.Files|Where-Object {$_.Path -match $statePattern})
    $overlap=$false
    $current=[Collections.Generic.HashSet[string]]::new()
    foreach($db in Get-ChildItem -LiteralPath $target -Force -File | Where-Object {$_.Name -match $statePattern}){
        Assert-PlainPath $db.FullName
        foreach($id in [ProjectStore]::ThreadIds($db.FullName)){[void]$current.Add($id)}
    }
    foreach($db in $states){
        foreach($id in [ProjectStore]::ThreadIds((Get-Payload $bundle $db.Path))){
            if ($current.Contains($id)) {$overlap=$true;break}
        }
    }
    if(!$overlap){throw 'No matching restored thread IDs. Check the selected account and backup before applying settings.'}
}
function Get-ProjectPlan($record) {
    if ($record.Version -ne 6) {throw 'This older backup contains no external project files. Recover them from the original disk.'}
    $roots=@($record.ProjectRoots)
    if (!$roots.Count){throw 'No project folders were backed up. Check Inventory.txt.'}
    $plan=@{}
    foreach ($root in $roots){
        Assert-ProjectRelative $root
        foreach ($parent in $plan.Keys){ Assert-Separate $parent $root }
        $plan[$root]=[Collections.Generic.List[object]]::new()
    }
    foreach($file in $record.Files){
        if ((Get-Area $file.Path) -ne 'projects'){continue}
        $relative=$file.Path.Substring(9)
        $matchesRoot=@($roots|Where-Object {$relative.StartsWith($_+'\',[StringComparison]::OrdinalIgnoreCase)})
        if($matchesRoot.Count -ne 1){throw "No unique project for $relative"}
        $plan[$matchesRoot[0]].Add($file)
    }
    $plan
}
function Restore-Directories($bundle,$record,$base,$action) {
    $plan=@{}
    $prefix=''
    if ($action -eq 'Projects'){
        $plan=Get-ProjectPlan $record
        $prefix='projects\'
    }elseif($action -eq 'Skills'){
        $skills=@($record.Files|Where-Object {(Get-Area $_.Path) -eq 'user-skills'})
        if(!$skills.Count){throw 'No user skills in this backup.'}
        $plan['.agents\skills']=$skills
        $prefix='user-skills\'
    }else{throw 'Unknown directory restore.'}
    $missing=@()
    foreach($key in $plan.Keys){
        $dest=Join-Path $base $key
        Assert-PlainPath $dest
        Assert-Separate $bundle $dest
        if(Test-Path -LiteralPath $dest) {Write-Warning "Keeping existing folder: $dest"}
        else {$missing+=$key; Write-Host "Create $dest ($($plan[$key].Count) files)"}
    }
    if(!$missing.Count){Write-Host 'Nothing to install.';return}
    Write-Host 'Only restore your own trusted files. Project scripts and skills can run code when used.'
    Confirm-Word ADD
    foreach($key in $missing){
        $dest=Join-Path $base $key
        $stage=Join-Path $base ('Codex-files-'+(New-Token))
        New-Folder $stage
        foreach ($file in $plan[$key]){
            $rel=$file.Path.Substring($prefix.Length)
            if($action -eq 'Projects'){$rel=$rel.Substring($key.Length+1)}
            Assert-Relative $rel
            Copy-Verified (Get-Payload $bundle $file.Path) ([IO.Path]::Combine($stage,$rel)) $file.SHA256
        }
        Assert-Closed
        Assert-PlainPath $dest
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        Move-Folder $stage $dest
        Write-Host "Added $dest"
    }
}
function Restore-Backup($bundle,$target,$action) {
    $bundle=Get-Canonical $bundle
    $target=Get-Canonical $target
    if ($target -notmatch '^[a-z]:\\Users\\[^\\]+\\\.codex$'){throw 'Use a standard local Windows profile.'}
    $base=[IO.Path]::GetDirectoryName($target)
    Assert-Separate $bundle $target
    Assert-PlainPath $target
    if ($action -ne 'Verify'){Assert-Closed}
    $record=Read-Manifest $bundle
    Write-Host "Backup created from $($record.OriginalHome) on $($record.Date)"
    $size=Test-Payload $bundle $record
    if ($action -eq 'Verify'){return}
    $old=[IO.Path]::GetDirectoryName($record.OriginalHome)
    if ($action -in 'Projects','Skills'){
        Restore-Directories $bundle $record $base $action
        return
    }
    if ($action -eq 'Worktrees'){
        Restore-WorktreeFiles $bundle $record $target
        return
    }
    $hasLayout=@($record.Files|Where-Object {$_.Path -eq $layout}).Count -eq 1
    if ($action -eq 'Sidebar'){
        if (!$hasLayout -or !(Test-Path -LiteralPath $target -PathType Container)){throw 'Restore the chats and sidebar first.'}
        Assert-SameHistory $bundle $record $target
        Write-Host "Reapply the saved projects, sections, pins and order to $target. Use the original account and workspace."
        Confirm-Word PROJECTS
        Assert-Closed
        $file=Join-Path $target $layout
        Assert-PlainPath $file
        $previous=Join-Path $base ('Codex-sidebar-before-'+(New-Token)+'.sqlite')
        $count=[ProjectStore]::Layout((Get-Payload $bundle $layout),$file,$previous,$old,$base)
        if(Test-Path -LiteralPath $previous){Write-Host "Previous selected settings: $previous"}
        Write-Host "Reapplied $count sidebar settings. Reopen Codex." -ForegroundColor Green
        return
    }
    if ($action -ne 'Restore'){throw 'Unknown restore action.'}
    if (([IO.DriveInfo]::new($base.Substring(0,3))).AvailableFreeSpace -lt ($size+128MB)){throw 'Insufficient free space for the staged profile.'}
    Write-Host "Restore to $target. Only use your own trusted backup. Includes any saved local instructions and skills."
    $exists=Test-Path -LiteralPath $target
    if ($exists) {Write-Warning 'Your current profile will be moved aside intact. Histories remain separate.'}
    if (!$hasLayout){Write-Warning 'No separate sidebar settings in this backup.'}
    if ($old -ne $base) {Write-Host "Remap active paths from $old to $base."}
    Confirm-Word RESTORE
    Assert-Closed
    $stage=Join-Path $base ('Codex-staging-'+(New-Token))
    New-Folder $stage
    Write-Host "Building $stage"
    $i=0
    foreach ($f in $record.Files) {
        if ((Get-Area $f.Path) -ne 'data'){continue}
        $i++
        if ($i%100 -eq 0){Write-Host "Staged $i files"}
        $from=Get-Payload $bundle $f.Path
        $to=[IO.Path]::Combine($stage,$f.Path)
        if ($f.Path -eq $layout) {
            [void][ProjectStore]::Layout($from,$to,$null,$old,$base)
        }else{
            Copy-Verified $from $to $f.SHA256
        }
    }
    Write-Host 'Checking staged databases and updating active paths...'
    foreach($file in Get-ChildItem -LiteralPath $stage -Force -File){
        if($file.Name -match $statePattern){ [ProjectStore]::RemapState($file.FullName,$old,$base) }
        elseif ($file.Name -match $dbPattern -and $file.Name.EndsWith('.sqlite')){[ProjectStore]::Check($file.FullName)}
    }
    if ($exists -ne (Test-Path -LiteralPath $target)){throw 'Profile changed during staging. Quit Codex and check the existing profile.'}
    Install-Profile $stage $target
    Write-Host 'RESTORED. Restore missing project files and personal skills separately if included.' -ForegroundColor Green
    Write-Host 'Sign in with your original account. If the sidebar changes, quit the app and choose Reapply sidebar.'
}
function Undo-Profile($target,$previous){
    Assert-Closed
    $previous=Get-Canonical $previous
    Assert-PlainPath $previous
    if ([IO.Path]::GetDirectoryName($target) -ne [IO.Path]::GetDirectoryName($previous) -or
        [IO.Path]::GetFileName($previous) -notmatch '^Codex-previous-\d{8}-\d{6}-[0-9a-f]{12}$' -or
        !(Test-Path -LiteralPath $previous -PathType Container)){throw 'Select a Codex-previous folder in your Windows profile.'}
    Write-Host "Switch to $previous. The current profile will be kept separately."
    Confirm-Word UNDO
    Install-Profile $previous $target
    Write-Host 'Previous profile active.'
}

# Restore files only. Git owns the bidirectional links to the main repository.
function Restore-WorktreeFiles($bundle,$record,$target) {
    $tree=Join-Path $target 'worktrees'
    if(!(Test-Path -LiteralPath $target -PathType Container)){throw 'Restore the chats first.'}
    if(Test-Path -LiteralPath $tree){throw "Existing $tree kept. Review archived worktrees manually."}
    $files=@($record.Files | Where-Object {$_.Path -like 'worktrees\*'})
    if(!$files.Count){throw 'No worktree files in this archive.'}
    Assert-SameHistory $bundle $record $target
    Write-Host "Copy $($files.Count) trusted worktree files to $tree."
    Write-Warning 'Git links may point to the old machine. Restore main repositories and verify or repair links before using these files.'
    Confirm-Word WORKTREES
    $stage=Join-Path $target ('worktree-staging-'+(New-Token))
    New-Folder $stage
    foreach($file in $files){
        $relative=$file.Path.Substring('worktrees\'.Length)
        Copy-Verified (Get-Payload $bundle $file.Path) ([IO.Path]::Combine($stage,$relative)) $file.SHA256
    }
    Assert-Closed
    Move-Folder $stage $tree
    Write-Host 'Worktree files restored. Git links were not changed. Check README.md for path changes.'
}
