[CmdletBinding()]
param(
    [ValidateSet('Backup','Verify','Restore','Projects','Sidebar','Skills','Undo','Worktrees')]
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
try {
    if ($PSVersionTable.PSEdition -ne 'Desktop'){throw 'Use Start.cmd or Windows PowerShell 5.1.'}
    . "$PSScriptRoot\src\Files.ps1"
    . "$PSScriptRoot\src\Backup.ps1"
    . "$PSScriptRoot\src\Restore.ps1"
    $target=Join-Path $env:USERPROFILE '.codex'
    if (($env:CODEX_HOME -and $env:CODEX_HOME.TrimEnd('\') -ne $target) -or $env:CODEX_SQLITE_HOME) {
        throw 'Custom home or database location detected. This tool supports standard Windows profiles.'
    }
    $interactive=!$Action
    if ($interactive){
        Write-Host 'Codex Migrate   |   Windows   |   Local only' -ForegroundColor Cyan
        Write-Host '  1  Back up this PC or an old Windows drive'
        Write-Host '  2  Verify a backup'
        Write-Host '  3  Restore chats and settings'
        Write-Host '  4  Restore missing project folders'
        Write-Host '  5  Reapply sidebar after sign-in'
        Write-Host '  6  Add missing personal skills folder'
        Write-Host '  7  Switch back to a previous profile'
        Write-Host '  8  Restore linked Git worktree files'
        $choice=Read-Host 'Choose a number or press Enter to cancel'
        if ($choice -notmatch '^[1-8]$'){throw 'Cancelled.'}
        $Action=@('Backup','Verify','Restore','Projects','Sidebar','Skills','Undo','Worktrees')[[int]$choice-1]
    }
    if($Action -eq 'Backup'){
        if($interactive){
            Write-Host "Default source: $target"
            if((Read-Host 'Type OLD to select a mounted old .codex folder, or press Enter for this PC') -eq 'OLD'){
                $Source=Select-Directory 'Select the old Windows user .codex folder'
            }
            $Full=(Read-Host 'Also archive private config, hooks, rules, plugins and worktrees for review? Type FULL to include') -eq 'FULL'
            $IncludeProjects=(Read-Host 'Include project folders under the old user profile, including .git and .env? Type FILES to include') -eq 'FILES'
        }
        if(!$Source){$Source=$target}
        $Source=Get-Canonical $Source
        if(!$Bundle){
            $parent=Select-Directory 'Choose a private backup drive or folder. A new Saved-Chats folder will be created.'
            $Bundle=Join-Path $parent ('Saved-Chats-'+(Get-Date -Format yyyyMMdd-HHmmss))
        }
        $original=$env:SystemDrive+$Source.Substring(2)
        Save-Profile $Source $original $Bundle $Full.IsPresent $IncludeProjects.IsPresent
    }elseif($Action -eq 'Undo'){
        if(!$Bundle){$Bundle=Select-Directory 'Select Codex-previous-... under your user profile'}
        Undo-Profile $target $Bundle
    }else{
        if(!$Bundle){$Bundle=Select-Bundle}
        Restore-Backup $Bundle $target $Action
    }
}catch{
    Write-Host "STOPPED - $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host 'Keep your source, backup and any staged or previous profiles.'
    exit 1
}
