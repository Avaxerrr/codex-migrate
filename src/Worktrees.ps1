# Accept only standard absolute Git pointer pairs inside this profile.
# Git performs repairs only after the user reviews and confirms the paths.
function Resolve-GitLink($path,$old,$base) {
    $path=$path.Replace('/','\')
    if ((Get-Canonical $path) -ne $path) { throw 'Expected an absolute local Git path.' }
    if(Test-Under $path $old){$path=$base+$path.Substring($old.Length)}
    if(!(Test-Under $path $base)){throw 'External repository. Inspect manually.'}
    Assert-Relative $path.Substring($base.Length+1)
    Assert-PlainPath $path
    $path
}
function Repair-Worktrees($bundle,$record,$target) {
    Assert-SameHistory $bundle $record $target
    $old=[IO.Path]::GetDirectoryName($record.OriginalHome)
    $base=[IO.Path]::GetDirectoryName($target)
    $links=@($record.Files|Where-Object {$_.Path -match '^worktrees\\.+\\\.git$'})
    if(!$links.Count){throw 'No linked Git pointers in this backup.'}
    $repairs=@()
    foreach($link in $links){
        $file=Join-Path $target $link.Path
        try {
            Assert-PlainPath $file
            $text=[IO.File]::ReadAllText($file).Trim()
            if ($text -notmatch '^gitdir: (.+)$'){throw 'Unknown Git pointer.'}
            $raw=$Matches[1].Replace('/','\')
            $admin=Resolve-GitLink $raw $old $base
            if ($admin -notmatch '^(.+)\\\.git\\worktrees\\[^\\]+$'){throw 'Unsupported Git metadata.'}
            $repo=$Matches[1]
            Assert-ProjectRelative $repo.Substring($base.Length+1)
            Assert-Separate $repo $bundle
            Assert-Separate $repo $target
            foreach($leaf in 'commondir','HEAD','gitdir'){Assert-PlainPath (Join-Path $admin $leaf)}
            if (!(Test-Path -LiteralPath "$admin\HEAD" -PathType Leaf) -or
                [IO.File]::ReadAllText("$admin\commondir").Trim().Replace('/','\') -ne '..\..'){
                throw 'Restore the main repository including .git first.'
            }
            $reverse=[IO.File]::ReadAllText("$admin\gitdir").Trim().Replace('/','\')
            if ((Resolve-GitLink $reverse $old $base) -ne $file){throw 'Worktree back reference mismatch.'}
            if($raw -eq $admin -and $reverse -eq $file){Write-Host "Linked: $file";continue}
            if (($raw -ne $admin -and (Test-Path -LiteralPath $raw)) -or
                ($reverse -ne $file -and (Test-Path -LiteralPath $reverse))){
                throw 'Original Git locations are still accessible. Check for two live copies before repairing manually.'
            }
            if((Get-Hash $file) -ne $link.SHA256){throw 'Changed pointer. Inspect manually.'}
            $work=[IO.Path]::GetDirectoryName($file)
            Write-Host "Repair $work using $repo"
            $repairs+=[pscustomobject]@{Repo=$repo;Work=$work;Admin=$admin}
        } catch {Write-Warning "Skipped $file. $($_.Exception.Message)"}
    }
    if(!$repairs.Count){Write-Host 'No eligible links need repair.';return}
    $git=(Get-Command git.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    Write-Host "Use $git only for trusted repositories. Git may also refresh other worktree links in those repositories."
    Confirm-Word REPAIR
    Assert-Closed
    foreach($item in $repairs){
        # Git reports normal repairs on stderr. Windows PowerShell can turn
        # redirected stderr into a terminating error before we see the exit code.
        $previousPreference=$ErrorActionPreference
        try {
            $ErrorActionPreference='Continue'
            $messages=& $git -C $item.Repo worktree repair $item.Work 2>&1
            $code=$LASTEXITCODE
        }finally{$ErrorActionPreference=$previousPreference}
        foreach($message in $messages){Write-Host "$message"}
        if($code){throw "Git repair failed for $($item.Work). Keep the backup."}
        $actual=& $git -C $item.Work rev-parse --absolute-git-dir
        if($LASTEXITCODE -or !$actual -or $actual.Replace('/','\') -ne $item.Admin){throw "Check Git metadata for $($item.Work)"}
        Write-Host "Linked: $($item.Work)"
    }
}
