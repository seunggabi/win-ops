#Requires -Modules Pester

BeforeAll {
    # Import module under test
    $modulePath = Join-Path $PSScriptRoot '..\..\lib\modules\OrphanAppCleanup.psm1'
    Import-Module $modulePath -Force

    # Mock core dependencies
    Mock Write-WinOpsLog -ModuleName OrphanAppCleanup {}
    Mock Move-WinOpsToTrash -ModuleName OrphanAppCleanup { return @{ Hash = 'test'; Size = 1024 } }
}

Describe 'OrphanAppCleanup Module' -Tag 'Unit', 'Module' {

    BeforeAll {
        # Every folder the module scans, redirected to TestDrive for each test
        $script:EnvNames = 'LOCALAPPDATA', 'APPDATA', 'ProgramData', 'USERPROFILE', 'PUBLIC', 'ProgramFiles', 'ProgramFiles(x86)'

        function New-AppFolder {
            param([string]$Path, [int]$Days)
            $null = New-Item -Path $Path -ItemType Directory -Force
            [IO.File]::WriteAllBytes((Join-Path $Path 'data.bin'), [byte[]]::new(2MB))
            (Get-Item -LiteralPath $Path).LastWriteTime = (Get-Date).AddDays(-$Days)
        }

        function New-Shortcut {
            param([string]$Path, [string]$Target)
            $null = New-Item -Path (Split-Path $Path -Parent) -ItemType Directory -Force
            $link = (New-Object -ComObject WScript.Shell).CreateShortcut($Path)
            $link.TargetPath = $Target
            $link.Save()
        }
    }

    BeforeEach {
        $script:Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:SavedEnv = @{}
        foreach ($name in $script:EnvNames) {
            $script:SavedEnv[$name] = [Environment]::GetEnvironmentVariable($name)
            $folder = Join-Path $script:Root ($name -replace '\W', '')
            $null = New-Item -Path $folder -ItemType Directory -Force
            [Environment]::SetEnvironmentVariable($name, $folder)
        }
        $script:Orphan = Join-Path $env:LOCALAPPDATA 'OrphanApp'
        $script:StartMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu'

        Mock Get-ItemProperty -ModuleName OrphanAppCleanup {
            [PSCustomObject]@{ DisplayName = 'Installed Tool' }
        }
    }

    AfterEach {
        foreach ($name in $script:EnvNames) {
            [Environment]::SetEnvironmentVariable($name, $script:SavedEnv[$name])
        }
    }

    Context 'Module Loading' {

        It 'Should load OrphanAppCleanup module successfully' {
            Get-Module OrphanAppCleanup | Should -Not -BeNullOrEmpty
        }

        It 'Should export expected functions' {
            $commands = Get-Command -Module OrphanAppCleanup
            $commands.Name | Should -Contain 'Find-WinOpsOrphanedAppData'
            $commands.Name | Should -Contain 'Clear-WinOpsOrphanedAppData'
        }
    }

    Context 'Find-WinOpsOrphanedAppData' {

        It 'Should find orphaned AppData folders' {
            New-AppFolder -Path $script:Orphan -Days 60
            New-AppFolder -Path (Join-Path $env:LOCALAPPDATA 'Installed Tool') -Days 60

            $result = Find-WinOpsOrphanedAppData -DataType AppData

            $result.TotalCount | Should -Be 1
            $result.AppDataFolders[0].Path | Should -Be $script:Orphan
        }

        It 'Should filter by minimum age' {
            New-AppFolder -Path (Join-Path $env:LOCALAPPDATA 'Old Orphan') -Days 60
            New-AppFolder -Path (Join-Path $env:LOCALAPPDATA 'New Orphan') -Days 10

            $result = Find-WinOpsOrphanedAppData -DataType AppData -MinAgeInDays 30

            $result.AppDataFolders.Name | Should -Be 'Old Orphan'
        }

        It 'Should skip system folders' {
            New-AppFolder -Path (Join-Path $env:LOCALAPPDATA 'Microsoft') -Days 100
            New-AppFolder -Path (Join-Path $env:LOCALAPPDATA 'Programs') -Days 100
            New-AppFolder -Path $script:Orphan -Days 100

            $result = Find-WinOpsOrphanedAppData -DataType AppData

            $result.AppDataFolders.Name | Should -Be 'OrphanApp'
        }

        It 'Should skip every folder when the installed applications cannot be read' {
            Mock Get-ItemProperty -ModuleName OrphanAppCleanup {}
            New-AppFolder -Path $script:Orphan -Days 100
            New-AppFolder -Path (Join-Path $env:ProgramFiles 'Some App') -Days 100

            $result = Find-WinOpsOrphanedAppData -DataType All -WarningVariable warnings -WarningAction SilentlyContinue

            $result.TotalCount | Should -Be 0
            $warnings | Should -Not -BeNullOrEmpty
        }

        It 'Should calculate folder size' {
            New-AppFolder -Path $script:Orphan -Days 50

            $result = Find-WinOpsOrphanedAppData -DataType AppData

            $result.AppDataFolders[0].SizeMB | Should -Be 2
            $result.TotalSizeMB | Should -Be 2
        }

        It 'Should include all required properties' {
            New-AppFolder -Path $script:Orphan -Days 45

            $folder = (Find-WinOpsOrphanedAppData -DataType AppData).AppDataFolders[0]

            $folder.Name | Should -Be 'OrphanApp'
            $folder.Path | Should -Not -BeNullOrEmpty
            $folder.Location | Should -Be $env:LOCALAPPDATA
            $folder.LastModified | Should -Not -BeNullOrEmpty
            $folder.AgeInDays | Should -BeGreaterThan 44
        }
    }

    Context 'Clear-WinOpsOrphanedAppData' {

        It 'Should remove orphaned app data' {
            New-AppFolder -Path $script:Orphan -Days 50

            $result = Clear-WinOpsOrphanedAppData -DataType AppData -Force -Confirm:$false

            $result.ItemsFound | Should -Be 1
            $result.ItemsRemoved | Should -Be 1
            $script:Orphan | Should -Not -Exist
        }

        It 'Should support DryRun mode' {
            New-AppFolder -Path $script:Orphan -Days 40

            $result = Clear-WinOpsOrphanedAppData -DataType AppData -DryRun

            $result.DryRun | Should -Be $true
            $result.ItemsFound | Should -Be 1
            $result.ItemsRemoved | Should -Be 0
            $script:Orphan | Should -Exist
        }

        It 'Should let WhatIf win over Force' {
            New-AppFolder -Path $script:Orphan -Days 40

            $null = Clear-WinOpsOrphanedAppData -DataType AppData -UseTrash -Force -WhatIf

            Should -Not -Invoke Move-WinOpsToTrash -ModuleName OrphanAppCleanup
            $script:Orphan | Should -Exist
        }

        It 'Should use trash when UseTrash is specified' {
            New-AppFolder -Path $script:Orphan -Days 35

            $null = Clear-WinOpsOrphanedAppData -DataType AppData -UseTrash -Force -Confirm:$false

            Should -Invoke Move-WinOpsToTrash -ModuleName OrphanAppCleanup -Times 1 -Exactly
            $script:Orphan | Should -Exist -Because 'only the mocked trash may take the folder'
        }

        It 'Should filter by minimum age' {
            $newOrphan = Join-Path $env:LOCALAPPDATA 'NewOrphan'
            New-AppFolder -Path $script:Orphan -Days 100
            New-AppFolder -Path $newOrphan -Days 20

            $result = Clear-WinOpsOrphanedAppData -DataType AppData -MinAgeInDays 60 -Force -Confirm:$false

            $result.ItemsRemoved | Should -Be 1
            $script:Orphan | Should -Not -Exist
            $newOrphan | Should -Exist
        }

        It 'Should skip currently installed applications' {
            $installed = Join-Path $env:LOCALAPPDATA 'Installed Tool'
            New-AppFolder -Path $installed -Days 50

            $result = Clear-WinOpsOrphanedAppData -Force -Confirm:$false

            $result.ItemsRemoved | Should -Be 0
            $installed | Should -Exist
        }
    }

    Context 'Orphaned shortcuts' {

        BeforeEach {
            $script:Broken = Join-Path $script:StartMenu 'Broken.lnk'
            $script:Valid = Join-Path $script:StartMenu 'Valid.lnk'
        }

        It 'Should find broken shortcuts' {
            New-Shortcut -Path $script:Broken -Target (Join-Path $script:Root 'missing\app.exe')

            $result = Find-WinOpsOrphanedAppData -DataType Shortcuts

            $result.TotalCount | Should -Be 1
            $result.OrphanedShortcuts[0].ShortcutPath | Should -Be $script:Broken
            $result.OrphanedShortcuts[0].TargetPath | Should -BeLike '*app.exe'
        }

        It 'Should skip valid shortcuts' {
            New-Shortcut -Path $script:Valid -Target (Join-Path $env:SystemRoot 'System32\notepad.exe')

            $result = Find-WinOpsOrphanedAppData -DataType Shortcuts

            $result.TotalCount | Should -Be 0
        }

        It 'Should check multiple locations' {
            $missing = Join-Path $script:Root 'missing\app.exe'
            New-Shortcut -Path $script:Broken -Target $missing
            New-Shortcut -Path (Join-Path $env:PUBLIC 'Desktop\Other.lnk') -Target $missing

            $result = Find-WinOpsOrphanedAppData -DataType Shortcuts

            $result.OrphanedShortcuts.ShortcutName | Sort-Object | Should -Be @('Broken.lnk', 'Other.lnk')
        }

        It 'Should remove broken shortcuts' {
            New-Shortcut -Path $script:Broken -Target (Join-Path $script:Root 'missing\app.exe')
            New-Shortcut -Path $script:Valid -Target (Join-Path $env:SystemRoot 'System32\notepad.exe')

            $result = Clear-WinOpsOrphanedAppData -DataType Shortcuts -Force -Confirm:$false

            $result.ItemsRemoved | Should -Be 1
            $script:Broken | Should -Not -Exist
            $script:Valid | Should -Exist
        }

        It 'Should support DryRun mode' {
            New-Shortcut -Path $script:Broken -Target (Join-Path $script:Root 'missing\app.exe')

            $result = Clear-WinOpsOrphanedAppData -DataType Shortcuts -DryRun

            $result.DryRun | Should -Be $true
            $result.ItemsRemoved | Should -Be 0
            $script:Broken | Should -Exist
        }
    }
}

Describe 'OrphanAppCleanup Integration Tests' -Tag 'Integration', 'Module' {

    BeforeEach {
        # Create test app data directory
        $script:TestAppDataDir = Join-Path $TestDrive 'AppData'
        New-Item -Path $script:TestAppDataDir -ItemType Directory -Force | Out-Null

        # Create orphaned app folders
        $oldOrphan = Join-Path $script:TestAppDataDir 'OldOrphanApp'
        $newOrphan = Join-Path $script:TestAppDataDir 'NewOrphanApp'

        New-Item -Path $oldOrphan -ItemType Directory -Force | Out-Null
        New-Item -Path $newOrphan -ItemType Directory -Force | Out-Null

        Set-Content -Path (Join-Path $oldOrphan 'data.dat') -Value 'old data'
        Set-Content -Path (Join-Path $newOrphan 'data.dat') -Value 'new data'

        (Get-Item $oldOrphan).LastWriteTime = (Get-Date).AddDays(-60)
        (Get-Item $newOrphan).LastWriteTime = (Get-Date).AddDays(-10)
    }

    It 'Should identify old orphaned folders' {
        $cutoffDate = (Get-Date).AddDays(-30)
        $oldFolders = Get-ChildItem $script:TestAppDataDir -Directory | Where-Object {
            $_.LastWriteTime -lt $cutoffDate
        }

        $oldFolders.Count | Should -Be 1
        $oldFolders[0].Name | Should -Be 'OldOrphanApp'
    }

    It 'Should calculate folder sizes correctly' {
        $folderSize = (Get-ChildItem (Join-Path $script:TestAppDataDir 'OldOrphanApp') -Recurse -File |
            Measure-Object -Property Length -Sum).Sum

        $folderSize | Should -BeGreaterThan 0
    }

    It 'Should enumerate all AppData subfolders' {
        $folders = Get-ChildItem $script:TestAppDataDir -Directory
        $folders.Count | Should -Be 2
    }
}
