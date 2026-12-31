[CmdletBinding()]
param(
    [ValidateSet('Backup','Verify','Restore','Projects','Sidebar','Skills','Undo','Worktrees','Complete','Review','Info','Repair')]
    [string]$Action,
    [string]$Bundle,
    [string]$Source,
    [switch]$Full,
    [switch]$IncludeProjects
)
$ErrorActionPreference='Stop'
function Select-Directory($message) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog=New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description=$message
    try {
        if ($dialog.ShowDialog() -ne 'OK'){throw 'Cancelled.'}
        $dialog.SelectedPath
    }finally{$dialog.Dispose()}
}
function Select-Bundle {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog=New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title='Select verified.json in your backup'
    $dialog.Filter='Backup manifest (verified.json)|verified.json'
    try {
        if ($dialog.ShowDialog() -ne 'OK'){throw 'Cancelled.'}
        [IO.Path]::GetDirectoryName($dialog.FileName)
    }finally{$dialog.Dispose()}
}

function Show-Menu($current) {
    Write-Host ''
    Write-Host '  CODEX MIGRATE    /    Windows    /    v1.1.0    /    Local only' -ForegroundColor Cyan
    if ($current){Write-Host "  Selected backup: $current" -ForegroundColor DarkCyan}
    else{Write-Host '  Choose a backup when prompted or press B to select one.'}
    Write-Host ''
    Write-Host '  1  Create a backup       2  Verify only'
    Write-Host '  3  Complete restore      4  Selective restore' -ForegroundColor Green
    Write-Host '  5  Reapply sidebar       6  Git worktrees'
    Write-Host '  7  Switch profile back   8  Backup information'
    Write-Host '  B  Change backup         0  Exit'
}
function Get-SelectiveAction {
    Write-Host '  1  Codex profile only         2  Customize a profile restore'
    Write-Host '  3  Missing project folders    4  Personal skills folder'
    Write-Host '  5  Sidebar only               6  Worktree files'
    Write-Host '  7  Export inactive config and other Review files'
    Write-Host '  0  Back'
    $pick=Read-Host 'Select'
    if($pick -match '^[1-7]$'){
        return @('Restore','Customize','Projects','Skills','Sidebar','Worktrees','Review')[[int]$pick-1]
    }
}
function Invoke-BackupWizard {
    Write-Host "Default source: $target"
    $from=$target
    if((Read-Host 'Type OLD to select a mounted old .codex folder, or press Enter for this PC') -eq 'OLD'){
        $from=Select-Directory 'Select the old Windows user .codex folder'
    }
    $archive=(Read-Host 'Type FULL to archive private config, hooks, rules, plugins and worktrees, or Enter to omit') -eq 'FULL'
    $projects=(Read-Host 'Type FILES to include project folders with .git and .env, or Enter to omit') -eq 'FILES'
    $out=New-BackupLocation
    $from=Get-Canonical $from
    Save-Profile $from ($env:SystemDrive+$from.Substring(2)) $out $archive $projects
    $script:current=$out
}
function New-BackupLocation {
    $parent=Select-Directory 'Choose a private backup location on another drive.'
    Join-Path $parent ('Saved-Chats-'+(Get-Date -Format yyyyMMdd-HHmmss))
}
function Set-Selection($path) {
    $path=Get-Canonical $path
    [void](Read-Manifest $path)
    $script:current=$path
}
function Invoke-Menu {
    $script:current=$null
    if($Bundle){
        try{Set-Selection $Bundle}catch{Write-Warning $_.Exception.Message}
    }
    $commands=@('Backup','Verify','Complete','Selective','Sidebar','Git','Undo','Info')
    while($true) {
        Show-Menu $script:current
        $choice=Read-Host 'Choose'
        if($choice -eq '0'){return}
        if($null -eq $choice -and [Console]::IsInputRedirected){return}
        try{
            if($choice -eq 'B'){Set-Selection (Select-Bundle);continue}
            if($choice -notmatch '^[1-8]$'){Write-Host 'Choose 1-8, B or 0.';continue}
            $operation=$commands[[int]$choice-1]
            if($operation -eq 'Backup'){Invoke-BackupWizard;continue}
            if($operation -eq 'Undo'){
                Undo-Profile $target (Select-Directory 'Choose a Codex-previous folder under your user profile')
                continue
            }
            if($operation -eq 'Selective'){
                $operation=Get-SelectiveAction
                if(!$operation){continue}
            }
            if($operation -eq 'Git'){
                $pick=Read-Host '1 Restore worktree files   2 Check or repair Git links   0 Back'
                if ($pick -eq '1'){$operation='Worktrees'}
                elseif($pick -eq '2'){$operation='Repair'}
                else{continue}
            }
            if(!$script:current){Set-Selection (Select-Bundle)}
            if($operation -eq 'Info'){Show-BackupInfo $script:current;continue}
            Restore-Backup $script:current $target $operation -Guided
            if($operation -eq 'Verify'){Write-Host 'Verification only. To migrate to this PC, choose 3. It includes verification.'}
        }catch{
            if($_.Exception.Message -eq 'Cancelled.'){Write-Host 'Cancelled.';continue}
            Write-Host "STOPPED - $($_.Exception.Message)" -ForegroundColor Yellow
            Write-Host 'Keep the original, the backup and any staged or previous profiles. Press B to change backups.'
        }
    }
}
try {
    if($PSVersionTable.PSEdition -ne 'Desktop'){throw 'Use Start.cmd or Windows PowerShell 5.1.'}
    . "$PSScriptRoot\src\Files.ps1"
    . "$PSScriptRoot\src\Backup.ps1"
    . "$PSScriptRoot\src\Restore.ps1"
    $target=Join-Path $env:USERPROFILE '.codex'
    if (($env:CODEX_HOME -and $env:CODEX_HOME.TrimEnd('\') -ne $target) -or $env:CODEX_SQLITE_HOME) {
        throw 'Custom home or database location detected. This tool supports standard Windows profiles.'
    }
    if(!$Action){Invoke-Menu;return}
    if($Action -eq 'Backup'){
        if(!$Source){$Source=$target}
        $Source=Get-Canonical $Source
        if(!$Bundle){$Bundle=New-BackupLocation}
        Save-Profile $Source ($env:SystemDrive+$Source.Substring(2)) $Bundle $Full.IsPresent $IncludeProjects.IsPresent
    }elseif($Action -eq 'Undo'){
        if(!$Bundle){$Bundle=Select-Directory 'Choose a Codex-previous folder under your user profile'}
        Undo-Profile $target $Bundle
    }else{
        if(!$Bundle){$Bundle=Select-Bundle}
        if($Action -eq 'Info'){Show-BackupInfo $Bundle}
        else{Restore-Backup $Bundle $target $Action}
    }
}catch{
    Write-Host "STOPPED - $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host 'Keep your source, backup and any staged or previous profiles.'
    exit 1
}
