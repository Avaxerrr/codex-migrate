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
. "$PSScriptRoot\Guided.ps1"
. "$PSScriptRoot\Worktrees.ps1"
function Restore-Backup($bundle,$target,$action,[switch]$Guided) {
    $bundle=Get-Canonical $bundle
    $target=Get-Canonical $target
    if ($target -notmatch '^[a-z]:\\Users\\[^\\]+\\\.codex$'){throw 'Use a standard local Windows profile.'}
    $base=[IO.Path]::GetDirectoryName($target)
    Assert-Separate $bundle $target
    Assert-PlainPath $target
    if ($action -ne 'Verify'){Assert-Closed}
    $fingerprint=Get-Hash (Join-Path $bundle 'verified.json')
    $record=Read-Manifest $bundle
    Write-Host "Backup created from $($record.OriginalHome) on $($record.Date)"
    $choices=Get-Choices $record
    if ($action -in 'Complete','Customize' -and $Guided){
        Write-Host 'Verification is included. Existing project and personal skills folders will be kept.'
        if(!$choices.Projects.Count){Write-Host 'This backup has no external project files. Recover those separately.'}
        Select-Plan $choices ($action -eq 'Customize')
    }
    [void](Test-Payload $bundle $record)
    if ((Get-Hash (Join-Path $bundle 'verified.json')) -ne $fingerprint){throw 'Backup manifest changed. Reselect your backup.'}
    if ($action -eq 'Verify'){return}
    $old=[IO.Path]::GetDirectoryName($record.OriginalHome)
    if ($action -in 'Complete','Customize','Restore','Projects','Skills','Review'){
        $groups=@($choices.Keys | Where-Object {$choices[$_].Selected})
        if($action -eq 'Restore'){$groups=@($groups | Where-Object {$_ -notin 'Projects','Skills'})}
        if($action -in 'Projects','Skills','Review'){$groups=@($action)}
        Invoke-Plan $bundle $target $record $groups $fingerprint
        return
    }
    if ($action -eq 'Repair'){
        Repair-Worktrees $bundle $record $target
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
    throw 'Unknown restore action.'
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
    $meter=New-Meter 'Worktrees' $files.Count ($files | Measure-Object -Property VerifiedBytes -Sum).Sum
    foreach($file in $files){
        $relative=$file.Path.Substring('worktrees\'.Length)
        Copy-Verified (Get-Payload $bundle $file.Path) ([IO.Path]::Combine($stage,$relative)) $file.SHA256
        Update-Meter $meter $file.VerifiedBytes
    }
    Assert-Closed
    Move-Folder $stage $tree
    Write-Host 'Worktree files restored. Choose 6, then 2 to check Git links if paths changed.'
}
