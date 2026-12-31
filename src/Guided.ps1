# A plan describes what is available in the selected manifest. The manifest is
# validated again before every operation, even if the menu remembers its path.
function Get-Group($name) {
    switch (Get-Area $name) {
        'projects' {return 'Projects'}
        'user-skills' {return 'Skills'}
        'Review' {if($name -like 'worktrees\*'){return 'Worktrees'};return 'Review'}
    }
    if ($name -eq $layout) {return 'Sidebar'}
    if ($name -match '^memories(_v2\\|\\|_\d+\.sqlite)'){return 'Memories'}
    if ($name -match '^(generated_images|attachments|visualizations)\\'){return 'Assets'}
    if ($name -match '^(skills|agents|prompts|pets)\\|^AGENTS(\.override)?\.md$'){return 'Personal'}
    'History'
}
function Get-Choices($record) {
    $labels=[ordered]@{
        History='Chats, archives and databases'
        Sidebar='Project layout, sections and pins'
        Memories='Local memories'
        Assets='Attachments, generated images and visualizations'
        Personal='Instructions, agents, local skills, prompts and pets'
        Projects='Missing project folders, including Git files'
        Skills='Missing personal skills folder'
        Worktrees='Linked worktree files (check Git links afterward)'
        Review='Export config, hooks and other Review files separately'
    }
    $items=[ordered]@{}
    foreach($key in $labels.Keys){
        $items[$key]=[pscustomobject]@{Label=$labels[$key];Count=0;Selected=($key -notin 'Worktrees','Review')}
    }
    foreach($file in $record.Files){$items[(Get-Group $file.Path)].Count++}
    foreach($item in $items.Values){if(!$item.Count){$item.Selected=$false}}
    $items
}
function Show-Choices($items,[switch]$Info) {
    $n=0
    foreach($key in $items.Keys){
        $n++
        $row=$items[$key]
        $status=if (!$row.Count){'absent'}elseif($Info){'saved'}elseif($row.Selected){'yes'}else{'skip'}
        Write-Host (' {0}  {1,-6}  {2,6} files   {3}' -f $n,$status,$row.Count,$row.Label)
    }
}
function Show-BackupInfo($bundle){
    $record=Read-Manifest $bundle
    Write-Host "Backup v$($record.Version)   $($record.Date)   $($record.OriginalHome)"
    Write-Host "$($record.Files.Count) manifest entries. Run Verify to check the files."
    Show-Choices (Get-Choices $record) -Info
    if($record.Version -eq 5){Write-Host 'Older archive. Recover external project files separately.'}
    else{Write-Host "Project folders: $(@($record.ProjectRoots).Count)"}
}
function Select-Plan($items,[bool]$custom) {
    do {
        Write-Host 'Restore plan' -ForegroundColor Cyan
        Show-Choices $items
        if (!$custom) {
            $key=Read-Host 'Enter = continue   C = customize   0 = back'
            if ($key -eq '0'){throw 'Cancelled.'}
            if (!$key){return}
            if ($key -eq 'C'){$custom=$true}
            continue
        }
        $key=Read-Host 'Toggle 2-9 (chats required)   Enter = continue   0 = back'
        if ($key -eq '0'){throw 'Cancelled.'}
        if (!$key){return}
        if ($key -match '^[2-9]$'){
            $row=$items[@($items.Keys)[[int]$key-1]]
            if($row.Count){$row.Selected=!$row.Selected}
            else{Write-Host 'This backup does not contain that category.'}
        }
    }while($true)
}
function Get-DirectoryJobs($record,$base,$bundle,$groups) {
    $jobs=[Collections.Generic.List[object]]::new()
    $folders=@{}
    if('Projects' -in $groups){
        $projects=Get-ProjectPlan $record
        foreach($key in $projects.Keys){$folders[$key]=@{Prefix=('projects\'+$key+'\');Entries=$projects[$key]}}
    }
    if('Skills' -in $groups){
        $skills=@($record.Files|Where-Object {$_.Path -like 'user-skills\*'})
        if(!$skills.Count){throw 'No personal skills folder in this backup.'}
        $folders['.agents\skills']=@{Prefix='user-skills\';Entries=$skills}
    }
    if('Review' -in $groups){
        $review=@($record.Files|Where-Object {(Get-Group $_.Path) -eq 'Review'})
        if(!$review.Count){throw 'No configuration archive in this backup.'}
        $folders['Codex-review-'+(New-Token)]=@{Prefix='';Entries=$review}
    }
    foreach($key in ($folders.Keys|Sort-Object)){
        $dest=Join-Path $base $key
        Assert-PlainPath $dest
        Assert-Separate $bundle $dest
        $skip=Test-Path -LiteralPath $dest
        if ($skip){Write-Warning "Keeping existing folder: $dest"}
        else{Write-Host "Add $dest ($($folders[$key].Entries.Count) files)"}
        $jobs.Add([pscustomobject]@{Destination=$dest;Skip=$skip;Entries=$folders[$key].Entries;Prefix=$folders[$key].Prefix;Stage=$null})
    }
    $jobs.ToArray()
}
function Get-ResumeRoots($base,$fingerprint,$bundle) {
    foreach($folder in Get-ChildItem -LiteralPath $base -Directory -Force -Filter 'Codex-staging-*' | Sort-Object LastWriteTime -Descending){
        if($folder.Name -notmatch '^Codex-staging-[a-f0-9]{12}$'){continue}
        $marker=Join-Path $folder.FullName 'source.sha256'
        try {
            Assert-Separate $folder.FullName $bundle
            Assert-PlainPath $marker
            if([IO.File]::Exists($marker) -and (Get-Item -LiteralPath $marker).Length -lt 150 -and
                [IO.File]::ReadAllText($marker).Trim() -eq $fingerprint){$folder.FullName}
        }catch{Write-Warning 'Ignoring an inaccessible staging folder.'}
    }
}
function Save-StagedFile($context,$entry,$relative) {
    $dest=[IO.Path]::Combine($context.Root,$relative)
    $source=Get-Payload $context.Bundle $entry.Path
    $verified=$false
    foreach($prior in $context.Resume){
        # Never trust a whole interrupted directory. Only move individually
        # validated copies out of tool-owned scratch space into a clean tree.
        $cached=[IO.Path]::Combine($prior,$relative)
        if(![IO.File]::Exists((Get-LongPath $cached))){continue}
        Assert-PlainPath $cached
        if((Get-Hash $cached) -ne $entry.SHA256){continue}
        [void][IO.Directory]::CreateDirectory((Get-LongPath ([IO.Path]::GetDirectoryName($dest))))
        [IO.File]::Move((Get-LongPath $cached),(Get-LongPath $dest))
        $context.Reused++
        $verified=$true
        break
    }
    if(!$verified){Copy-Verified $source $dest $entry.SHA256}
    Update-Meter $context.Meter $entry.VerifiedBytes
}
function Invoke-Plan($bundle,$target,$record,$groups,$fingerprint) {
    $base=[IO.Path]::GetDirectoryName($target)
    $old=[IO.Path]::GetDirectoryName($record.OriginalHome)
    $profile='History' -in $groups
    $exists=Test-Path -LiteralPath $target
    $jobs=@(Get-DirectoryJobs $record $base $bundle $groups)
    $pending=@($jobs|Where-Object {!$_.Skip})
    $skipped=$jobs.Count-$pending.Count
    $core=@($record.Files | Where-Object {$profile -and (Get-Group $_.Path) -in $groups -and (Get-Area $_.Path) -in 'data','Review' -and (Get-Group $_.Path) -ne 'Review'})
    if(!$profile -and !$pending.Count){Write-Host "No changes. Existing folders kept: $skipped";return}
    $total=[long]0
    $count=0
    foreach($file in $core){$total+=$file.VerifiedBytes;$count++}
    foreach($job in $pending){foreach($file in $job.Entries){$total+=$file.VerifiedBytes;$count++}}
    $resume=@(Get-ResumeRoots $base $fingerprint $bundle)
    if ($resume.Count){Write-Host 'Interrupted restore found. Reusing only files that pass a fresh checksum.'}
    if ($profile) {
        Write-Host "Restore to $target. Only use your own trusted backup."
        if($exists){Write-Warning 'Your existing profile, including any worktrees, will be moved aside intact. Histories stay separate.'}
        if($old -ne $base){Write-Host "Remap active paths from $old to $base."}
        if('Sidebar' -notin $groups){Write-Warning 'No sidebar settings selected.'}
    }
    if('Worktrees' -in $groups){Write-Warning 'Check main repositories and Git links before using worktree files.'}
    if('Review' -in $groups){Write-Warning 'Review files remain inactive. Protect the exported folder.'}
    Write-Host "Selected $count files ($(Format-Size $total)). Existing folders skipped: $skipped."
    $free=([IO.DriveInfo]::new($base.Substring(0,3))).AvailableFreeSpace
    if(!$resume.Count -and $free -lt ($total+128MB)){throw 'Insufficient space to stage the selected files.'}
    if($profile){Confirm-Word RESTORE}else{Confirm-Word ADD}
    Assert-Closed
    $root=Join-Path $base ('Codex-staging-'+(New-Token))
    New-Folder $root
    [IO.File]::WriteAllText((Join-Path $root 'source.sha256'),$fingerprint)
    $ctx=@{Root=$root;Resume=$resume;Reused=0;Bundle=$bundle;Meter=(New-Meter 'Staging' $count $total)}
    Write-Host "Building $root"
    $stage=Join-Path $root 'profile'
    foreach($f in $core){
        if($f.Path -eq $layout){
            [void][IO.Directory]::CreateDirectory($stage)
            [void][ProjectStore]::Layout((Get-Payload $bundle $layout),(Join-Path $stage $layout),$null,$old,$base)
            Update-Meter $ctx.Meter $f.VerifiedBytes
        }else{Save-StagedFile $ctx $f ('profile\'+$f.Path)}
    }
    foreach($job in $pending){
        $dir='extras\'+$job.Destination.Substring($base.Length+1)
        $job.Stage=Join-Path $root $dir
        [void][IO.Directory]::CreateDirectory($job.Stage)
        foreach($f in $job.Entries){
            $rel=$f.Path.Substring($job.Prefix.Length)
            Assert-Relative $rel
            Save-StagedFile $ctx $f ($dir+'\'+$rel)
        }
    }
    $activated=$false
    $added=0
    try {
        if($profile){
            Write-Host 'Checking staged databases and updating active paths...'
            foreach($file in Get-ChildItem -LiteralPath $stage -Force -File){
                if($file.Name -match $statePattern){[ProjectStore]::RemapState($file.FullName,$old,$base)}
                elseif($file.Name -match $dbPattern -and $file.Name.EndsWith('.sqlite')){[ProjectStore]::Check($file.FullName)}
            }
            if($exists -ne (Test-Path -LiteralPath $target)){throw 'Profile changed during staging. Check the current profile.'}
            Install-Profile $stage $target
            $activated=$true
        }
        foreach($job in $pending){
            Assert-Closed
            Assert-PlainPath $job.Destination
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($job.Destination))
            Move-Folder $job.Stage $job.Destination
            $added++
            Write-Host "Added $($job.Destination)"
        }
    }catch{
        Write-Warning "Profile activated: $activated. Additional folders installed: $added of $($pending.Count)."
        if($activated){Write-Warning 'Use Selective restore for remaining folders. Do not repeat the profile switch.'}
        throw
    }
    # Remove only empty staging directories from this completed operation.
    try{
        [IO.File]::Delete((Join-Path $root 'source.sha256'))
        foreach($dir in ([IO.Directory]::GetDirectories($root,'*',[IO.SearchOption]::AllDirectories) | Sort-Object Length -Descending)){
            [IO.Directory]::Delete($dir)
        }
        [IO.Directory]::Delete($root)
    }catch{Write-Warning "Staging directory retained: $root"}
    Write-Host "RESTORED. Profile files: $($core.Count). Folders added: $added. Existing folders kept: $skipped. Files reused: $($ctx.Reused)." -ForegroundColor Green
    if ($profile){
        Write-Host 'Sign in with your original account and workspace, then check the sidebar.'
        if('Sidebar' -in $groups){Write-Host 'If projects or sections disappear, quit including the tray and choose 5 here.' -ForegroundColor Cyan}
    }
}
