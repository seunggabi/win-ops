#Requires -Version 5.1

<#
.SYNOPSIS
    Win-Ops installation script.

.DESCRIPTION
    Installs Win-Ops system cleanup tool with the following steps:
    - Verifies PowerShell 7+ is installed (required for parallel execution)
    - Creates necessary directory structure
    - Copies files to installation directory
    - Optionally adds Win-Ops to PATH
    - Optionally installs scheduled task

.PARAMETER InstallPath
    Installation directory. Default: $env:LOCALAPPDATA\win-ops

.PARAMETER AddToPath
    Add Win-Ops bin directory to user PATH

.PARAMETER InstallScheduledTask
    Install scheduled task for automatic cleanup

.PARAMETER ScheduleInterval
    Scheduled task interval (Hourly, Daily, Weekly). Default: Hourly

.PARAMETER SkipPowerShell7Check
    Skip PowerShell 7 version check (not recommended)

.EXAMPLE
    .\install.ps1
    # Basic installation

.EXAMPLE
    .\install.ps1 -AddToPath -InstallScheduledTask
    # Full installation with PATH and scheduled task

.EXAMPLE
    .\install.ps1 -InstallPath "C:\Tools\win-ops" -AddToPath
    # Custom installation path
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$InstallPath = (Join-Path $env:LOCALAPPDATA 'win-ops'),

    [Parameter()]
    [switch]$AddToPath,

    [Parameter()]
    [switch]$InstallScheduledTask,

    [Parameter()]
    [ValidateSet('Hourly', 'Daily', 'Weekly')]
    [string]$ScheduleInterval = 'Hourly',

    [Parameter()]
    [switch]$SkipPowerShell7Check
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Determine source path (local clone vs remote irm|iex)
$scriptRoot = $PSScriptRoot
$tempDownload = $null

if (-not $scriptRoot -or -not (Test-Path (Join-Path $scriptRoot 'bin\win-ops.ps1'))) {
    # Running via irm|iex — download repo from GitHub
    Write-Host "[INFO] Remote installation detected. Downloading win-ops..." -ForegroundColor Cyan
    $zipUrl = 'https://github.com/seunggabi/win-ops/archive/refs/heads/main.zip'
    $tempDownload = Join-Path $env:TEMP "win-ops-install-$(Get-Date -Format 'yyyyMMddHHmmss')"
    $zipPath = "$tempDownload.zip"

    try {
        Invoke-RestMethod -Uri $zipUrl -OutFile $zipPath
        Expand-Archive -Path $zipPath -DestinationPath $tempDownload -Force
        $scriptRoot = Get-ChildItem -Path $tempDownload -Directory | Select-Object -First 1 -ExpandProperty FullName
        Remove-Item -Path $zipPath -Force -ErrorAction SilentlyContinue
    } catch {
        Write-Host "[ERROR] Failed to download win-ops: $_" -ForegroundColor Red
        exit 1
    }
}

# Import I18n module
$i18nModule = Join-Path $scriptRoot 'lib\core\I18n.psm1'
if (Test-Path $i18nModule) {
    Import-Module $i18nModule -Force
    Initialize-WinOpsI18n
}

#region Helper Functions

function Write-InstallMessage {
    param(
        [string]$Message,
        [ValidateSet('Info', 'Success', 'Warning', 'Error')]
        [string]$Type = 'Info'
    )

    $color = switch ($Type) {
        'Info'    { 'Cyan' }
        'Success' { 'Green' }
        'Warning' { 'Yellow' }
        'Error'   { 'Red' }
    }

    $prefix = switch ($Type) {
        'Info'    { if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) { Get-WinOpsMessage -Key 'Status_Info' } else { '[INFO]' } }
        'Success' { if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) { Get-WinOpsMessage -Key 'Status_Success' } else { '[OK]' } }
        'Warning' { if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) { Get-WinOpsMessage -Key 'Status_Warning' } else { '[WARN]' } }
        'Error'   { if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) { Get-WinOpsMessage -Key 'Status_Error' } else { '[ERROR]' } }
    }

    Write-Host "$prefix $Message" -ForegroundColor $color
}

function Test-IsElevated {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-PowerShell7Installed {
    try {
        $pwshPath = (Get-Command pwsh -ErrorAction SilentlyContinue).Path
        if ($pwshPath) {
            $version = & pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'
            $msg = if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) {
                "Found PowerShell: $version at $pwshPath"
            } else {
                "Found PowerShell: $version at $pwshPath"
            }
            Write-InstallMessage $msg -Type Info
            return $true
        }
        return $false
    } catch {
        return $false
    }
}

function Add-WinOpsToPath {
    param([string]$BinPath)

    $currentPath = [Environment]::GetEnvironmentVariable('Path', 'User')

    if ($currentPath -like "*$BinPath*") {
        $msg = if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) {
            Get-WinOpsMessage -Key 'InstallScript_AlreadyInPath'
        } else {
            "Win-Ops is already in PATH"
        }
        Write-InstallMessage $msg -Type Info
        return
    }

    try {
        $newPath = "$currentPath;$BinPath"
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
        $msg = if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) {
            Get-WinOpsMessage -Key 'InstallScript_AddedToPath' -Args $BinPath
        } else {
            "Added to PATH: $BinPath"
        }
        Write-InstallMessage $msg -Type Success
        $msg2 = if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) {
            Get-WinOpsMessage -Key 'InstallScript_RestartTerminal'
        } else {
            "Restart your terminal for PATH changes to take effect"
        }
        Write-InstallMessage $msg2 -Type Warning
    } catch {
        $msg = if (Get-Command Get-WinOpsMessage -ErrorAction SilentlyContinue) {
            Get-WinOpsMessage -Key 'InstallScript_AddToPathFailed' -Args $_
        } else {
            "Failed to add to PATH: $_"
        }
        Write-InstallMessage $msg -Type Error
        throw
    }
}

function Test-WinOpsInteractiveSession {
    param(
        [string[]]$CommandLineArgs = @([Environment]::GetCommandLineArgs())
    )

    try {
        # Host started with -NonInteractive: Read-Host would throw
        foreach ($arg in $CommandLineArgs) {
            if ($arg -match '^[-/]noni') { return $false }
        }
        return ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected)
    } catch {
        return $false
    }
}

function Invoke-WinOpsStarOffer {
    # One-time, opt-in offer to star the repo on GitHub. Never throws, never
    # stars without an explicit "y", and never changes $LASTEXITCODE.
    param(
        [string]$MarkerPath
    )

    $repo = 'seunggabi/win-ops'
    $repoUrl = "https://github.com/$repo"
    $savedExitCode = Get-Variable -Name LASTEXITCODE -Scope Global -ValueOnly -ErrorAction SilentlyContinue

    try {
        # Native stderr + 'Stop' can raise NativeCommandError in Windows PowerShell 5.1
        $ErrorActionPreference = 'Continue'

        if ($env:WIN_OPS_NO_STAR) { return }
        if (-not $MarkerPath) { $MarkerPath = Join-Path $env:LOCALAPPDATA 'win-ops\star-offered' }
        if (-not (Test-WinOpsInteractiveSession)) { return }
        if (Test-Path -LiteralPath $MarkerPath) { return }

        # Record the offer first so re-running the installer never asks twice
        try {
            $markerDir = Split-Path -Parent $MarkerPath
            if ($markerDir -and -not (Test-Path -LiteralPath $markerDir)) {
                New-Item -Path $markerDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }
            Set-Content -LiteralPath $MarkerPath -Value (Get-Date -Format 'o') -Encoding ASCII -ErrorAction Stop
        } catch {
            return
        }

        $linkLine = "If win-ops is useful to you, a GitHub star helps: $repoUrl"

        if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
            Write-Host $linkLine -ForegroundColor Gray
            return
        }

        $checkOutput = & gh api --hostname github.com "user/starred/$repo" 2>&1 | Out-String
        $checkExit = $global:LASTEXITCODE

        if ($checkExit -eq 0) { return }
        if ($checkOutput -notmatch 'HTTP 404') {
            Write-Host $linkLine -ForegroundColor Gray
            return
        }

        $answer = $null
        try {
            $answer = Read-Host "Star $repo on GitHub now? (y/N)"
        } catch {
            $answer = $null
        }
        if (-not $answer -or $answer -notmatch '^\s*y') { return }

        $null = & gh api --hostname github.com -X PUT "user/starred/$repo" 2>&1 | Out-String
        if ($global:LASTEXITCODE -eq 0) {
            Write-Host "Thank you for the star!" -ForegroundColor Green
        } else {
            Write-Host $linkLine -ForegroundColor Gray
        }
    } catch {
        # The offer is optional; nothing here may fail the install
    } finally {
        $global:LASTEXITCODE = $savedExitCode
    }
}

#endregion

#region Installation Steps

Write-Host ""
Write-Host "+========================================+" -ForegroundColor Cyan
Write-Host "|      Win-Ops Installation Script      |" -ForegroundColor Cyan
Write-Host "+========================================+" -ForegroundColor Cyan
Write-Host ""

# Step 1: Check PowerShell version
Write-InstallMessage "Step 1: Checking PowerShell version..." -Type Info

$currentVersion = $PSVersionTable.PSVersion
Write-InstallMessage "Current PowerShell version: $currentVersion" -Type Info

if (-not $SkipPowerShell7Check) {
    if (-not (Test-PowerShell7Installed)) {
        Write-InstallMessage "PowerShell 7+ is required for parallel execution features" -Type Warning
        Write-Host ""
        Write-Host "Install PowerShell 7+ from: https://aka.ms/powershell" -ForegroundColor Yellow
        Write-Host "Or run: winget install --id Microsoft.PowerShell --source winget" -ForegroundColor Yellow
        Write-Host ""

        $continue = Read-Host "Continue installation without PowerShell 7? (y/N)"
        if ($continue -ne 'y') {
            Write-InstallMessage "Installation cancelled" -Type Warning
            exit 1
        }

        Write-InstallMessage "Continuing without PowerShell 7 (parallel features will be disabled)" -Type Warning
    } else {
        Write-InstallMessage "PowerShell 7+ detected" -Type Success
    }
} else {
    Write-InstallMessage "Skipping PowerShell 7 check (as requested)" -Type Warning
}

# Step 2: Create installation directory
Write-InstallMessage "Step 2: Creating installation directory..." -Type Info

if (Test-Path $InstallPath) {
    Write-InstallMessage "Installation directory already exists: $InstallPath" -Type Warning

    $overwrite = Read-Host "Overwrite existing installation? (y/N)"
    if ($overwrite -ne 'y') {
        Write-InstallMessage "Installation cancelled" -Type Warning
        exit 1
    }

    Write-InstallMessage "Updating program files (preserving logs/trash)..." -Type Info
    # Only remove program directories, preserve user data (logs, trash, snapshots)
    foreach ($dir in @('bin', 'lib', 'config', 'scheduler', 'resources')) {
        $target = Join-Path $InstallPath $dir
        if (Test-Path $target) {
            Remove-Item -Path $target -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    # Remove module manifest
    $psd1 = Join-Path $InstallPath 'win-ops.psd1'
    if (Test-Path $psd1) { Remove-Item -Path $psd1 -Force -ErrorAction SilentlyContinue }
}

try {
    New-Item -Path $InstallPath -ItemType Directory -Force | Out-Null
    Write-InstallMessage "Created: $InstallPath" -Type Success
} catch {
    Write-InstallMessage "Failed to create installation directory: $_" -Type Error
    exit 1
}

# Step 3: Create directory structure
Write-InstallMessage "Step 3: Creating directory structure..." -Type Info

$directories = @(
    'bin',
    'lib\core',
    'lib\modules',
    'lib\utils',
    'config',
    'scheduler',
    'resources',
    'logs'
)

foreach ($dir in $directories) {
    $fullPath = Join-Path $InstallPath $dir
    New-Item -Path $fullPath -ItemType Directory -Force | Out-Null
    Write-Verbose "Created: $fullPath"
}

Write-InstallMessage "Directory structure created" -Type Success

# Step 4: Copy files
Write-InstallMessage "Step 4: Copying files..." -Type Info

$sourcePath = $scriptRoot

try {
    # Copy main executable
    Copy-Item -Path (Join-Path $sourcePath 'bin\win-ops.ps1') -Destination (Join-Path $InstallPath 'bin') -Force
    Write-Verbose "Copied: bin\win-ops.ps1"

    # Copy core modules
    Get-ChildItem -Path (Join-Path $sourcePath 'lib\core') -Filter '*.psm1' | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination (Join-Path $InstallPath 'lib\core') -Force
        Write-Verbose "Copied: lib\core\$($_.Name)"
    }

    # Copy cleanup modules
    Get-ChildItem -Path (Join-Path $sourcePath 'lib\modules') -Filter '*.psm1' | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination (Join-Path $InstallPath 'lib\modules') -Force
        Write-Verbose "Copied: lib\modules\$($_.Name)"
    }

    # Copy utility modules
    Get-ChildItem -Path (Join-Path $sourcePath 'lib\utils') -Filter '*.psm1' | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination (Join-Path $InstallPath 'lib\utils') -Force
        Write-Verbose "Copied: lib\utils\$($_.Name)"
    }

    # Copy config files
    Get-ChildItem -Path (Join-Path $sourcePath 'config') -Filter '*.json' | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination (Join-Path $InstallPath 'config') -Force
        Write-Verbose "Copied: config\$($_.Name)"
    }

    # Copy scheduler files
    Get-ChildItem -Path (Join-Path $sourcePath 'scheduler') | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination (Join-Path $InstallPath 'scheduler') -Force
        Write-Verbose "Copied: scheduler\$($_.Name)"
    }

    # Copy resources (i18n language files)
    $resourcesSource = Join-Path $sourcePath 'resources'
    if (Test-Path $resourcesSource) {
        Get-ChildItem -Path $resourcesSource -Filter '*.json' | ForEach-Object {
            Copy-Item -Path $_.FullName -Destination (Join-Path $InstallPath 'resources') -Force
            Write-Verbose "Copied: resources\$($_.Name)"
        }
    }

    # Copy module manifest
    if (Test-Path (Join-Path $sourcePath 'win-ops.psd1')) {
        Copy-Item -Path (Join-Path $sourcePath 'win-ops.psd1') -Destination $InstallPath -Force
        Write-Verbose "Copied: win-ops.psd1"
    }

    Write-InstallMessage "Files copied successfully" -Type Success
} catch {
    Write-InstallMessage "Failed to copy files: $_" -Type Error
    exit 1
}

# Step 5: Add to PATH (optional)
if ($AddToPath) {
    Write-InstallMessage "Step 5: Adding to PATH..." -Type Info
    $binPath = Join-Path $InstallPath 'bin'
    Add-WinOpsToPath -BinPath $binPath
} else {
    Write-InstallMessage "Step 5: Skipping PATH addition (use -AddToPath to enable)" -Type Info
}

# Step 6: Install scheduled task (optional, or auto-update if already installed)
$taskAlreadyExists = Get-ScheduledTask -TaskName "Win-Ops System Cleanup" -ErrorAction SilentlyContinue

if ($InstallScheduledTask -or $taskAlreadyExists) {
    $reason = if ($taskAlreadyExists -and -not $InstallScheduledTask) { "updating existing" } else { "installing" }
    Write-InstallMessage "Step 6: $(if ($taskAlreadyExists -and -not $InstallScheduledTask) { 'Updating existing scheduled task (auto-detected)...' } else { 'Installing scheduled task...' })" -Type Info

    if (-not (Test-IsElevated)) {
        Write-InstallMessage "Administrator privileges required for scheduled task installation" -Type Error
        Write-InstallMessage "Re-run this script as Administrator with -InstallScheduledTask" -Type Warning
    } else {
        try {
            $schedulerModule = Join-Path $InstallPath 'scheduler\TaskScheduler.psm1'
            Import-Module $schedulerModule -Force

            Install-WinOpsScheduledTask -Interval $ScheduleInterval -Force
            Write-InstallMessage "Scheduled task $reason successfully" -Type Success
        } catch {
            Write-InstallMessage "Failed to $reason scheduled task: $_" -Type Error
            Write-InstallMessage "You can install it manually later using: Install-WinOpsScheduledTask" -Type Info
        }
    }
} else {
    Write-InstallMessage "Step 6: Skipping scheduled task installation (use -InstallScheduledTask to enable)" -Type Info
}

#endregion

#region Summary

Write-Host ""
Write-Host "+========================================+" -ForegroundColor Green
Write-Host "|     Installation Complete!            |" -ForegroundColor Green
Write-Host "+========================================+" -ForegroundColor Green
Write-Host ""

Write-Host "Installation Summary:" -ForegroundColor Cyan
Write-Host "  Install Path: $InstallPath" -ForegroundColor White
Write-Host "  Added to PATH: $(if ($AddToPath) { 'Yes' } else { 'No' })" -ForegroundColor White
Write-Host "  Scheduled Task: $(if ($InstallScheduledTask) { 'Installed' } else { 'Not Installed' })" -ForegroundColor White
Write-Host ""

Write-Host "Quick Start:" -ForegroundColor Cyan

if ($AddToPath) {
    Write-Host "  Restart your terminal, then run:" -ForegroundColor Yellow
    Write-Host "  > win-ops --help" -ForegroundColor White
} else {
    Write-Host "  Run from installation directory:" -ForegroundColor Yellow
    Write-Host "  > & '$InstallPath\bin\win-ops.ps1' --help" -ForegroundColor White
    Write-Host ""
    Write-Host "  Or add to PATH manually:" -ForegroundColor Yellow
    Write-Host "  > `$env:Path += ';$InstallPath\bin'" -ForegroundColor White
}

Write-Host ""
Write-Host "Documentation: https://github.com/seunggabi/win-ops" -ForegroundColor Gray
Write-Host ""

# Clean up temp download if used
if ($tempDownload -and (Test-Path $tempDownload)) {
    Remove-Item -Path $tempDownload -Recurse -Force -ErrorAction SilentlyContinue
}

# Optional one-time star offer (skipped with WIN_OPS_NO_STAR=1, when non-interactive, or once offered).
# Runs last so an interrupted prompt cannot leave the temp download behind.
Invoke-WinOpsStarOffer

#endregion
