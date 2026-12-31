#Requires -Modules Pester

BeforeAll {
    # Import module under test
    $modulePath = Join-Path $PSScriptRoot '..\..\lib\modules\TmpCleanup.psm1'
    Import-Module $modulePath -Force

    # Mock core dependencies
    Mock Write-WinOpsLog -ModuleName TmpCleanup {}
    Mock Move-WinOpsToTrash -ModuleName TmpCleanup { return @{ Hash = 'test'; Size = 1024 } }
}

Describe 'TmpCleanup Module' -Tag 'Unit', 'Module' {

    Context 'Get-WinOpsTempFileInfo' {

        It 'Should return temp file information for all locations' {
            Mock Get-ChildItem -ModuleName TmpCleanup {
                @(
                    [PSCustomObject]@{
                        Name = 'temp.tmp'
                        Length = 2048
                        LastWriteTime = (Get-Date).AddDays(-15)
                        PSIsContainer = $false
                    }
                )
            }

            $result = Get-WinOpsTempFileInfo -Location All

            $result | Should -Not -BeNullOrEmpty
            $result[0].Location | Should -Not -BeNullOrEmpty
            $result[0].FileCount | Should -BeGreaterThan -1
        }

        It 'Should return specific location information' {
            $result = Get-WinOpsTempFileInfo -Location UserTemp

            $result | Should -Not -BeNullOrEmpty
            $result.Location | Should -Be 'UserTemp'
            $result.Description | Should -Be 'User temporary files'
        }

        It 'Should filter by age' {
            Mock Get-ChildItem -ModuleName TmpCleanup {
                @(
                    [PSCustomObject]@{
                        Name = 'old.tmp'
                        Length = 1024
                        LastWriteTime = (Get-Date).AddDays(-60)
                        PSIsContainer = $false
                    }
                    [PSCustomObject]@{
                        Name = 'new.tmp'
                        Length = 2048
                        LastWriteTime = (Get-Date).AddDays(-5)
                        PSIsContainer = $false
                    }
                )
            }

            $result = Get-WinOpsTempFileInfo -Location UserTemp -AgeInDays 30

            $result | Should -Not -BeNullOrEmpty
        }

        It 'Should include all required properties' {
            $result = Get-WinOpsTempFileInfo -Location UserTemp

            $result.Location | Should -Not -BeNullOrEmpty
            $result.Description | Should -Not -BeNullOrEmpty
            $result.FileCount | Should -BeGreaterThan -1
            $result.TotalSize | Should -BeGreaterThan -1
            $result.TotalSizeMB | Should -BeGreaterThan -1
            $result.DefaultAgeInDays | Should -BeGreaterThan -1
            $result.Paths | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Clear-WinOpsTempFiles' {

        # These run against real files under TestDrive, because the module checks
        # for file locks through .NET, which cannot be mocked.
        BeforeAll {
            $script:SavedPaths = InModuleScope TmpCleanup {
                $saved = @{}
                foreach ($key in $script:TempLocations.Keys) { $saved[$key] = $script:TempLocations[$key].Paths }
                $saved
            }

            function New-AgedFile {
                param([string]$Path, [int]$Days)
                $null = [IO.Directory]::CreateDirectory((Split-Path $Path -Parent))
                [IO.File]::WriteAllText($Path, 'temp data')
                [IO.File]::SetLastWriteTime($Path, (Get-Date).AddDays(-$Days))
            }

            function Set-FolderAge {
                param([string]$Path, [int]$Days)
                [IO.Directory]::SetLastWriteTime($Path, (Get-Date).AddDays(-$Days))
            }
        }

        BeforeEach {
            # Every location, so that no test can reach a real one
            $script:Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            InModuleScope TmpCleanup -Parameters @{ Root = $script:Root } {
                foreach ($key in @($script:TempLocations.Keys)) {
                    $script:TempLocations[$key].Paths = @(Join-Path $Root $key)
                }
            }
            $script:UserTemp = Join-Path $script:Root 'UserTemp'
            $script:OldFile = Join-Path $script:UserTemp 'old.tmp'
            New-AgedFile -Path $script:OldFile -Days 30
        }

        AfterAll {
            InModuleScope TmpCleanup -Parameters @{ Saved = $script:SavedPaths } {
                foreach ($key in $Saved.Keys) { $script:TempLocations[$key].Paths = $Saved[$key] }
            }
        }

        It 'Should clear temp files from specified location' {
            $newFile = Join-Path $script:UserTemp 'new.tmp'
            New-AgedFile -Path $newFile -Days 1

            $result = Clear-WinOpsTempFiles -Location UserTemp -Force -Confirm:$false

            $result.Location | Should -Be 'UserTemp'
            $result.RemovedCount | Should -Be 1
            $script:OldFile | Should -Not -Exist
            $newFile | Should -Exist
        }

        It 'Should support DryRun mode' {
            $result = Clear-WinOpsTempFiles -Location UserTemp -DryRun

            $result | Should -Not -BeNullOrEmpty
            $result.WouldRemove | Should -Be $true
            $result.RemovedCount | Should -Be 0
            $script:OldFile | Should -Exist
        }

        It 'Should let WhatIf win over Force' {
            $null = Clear-WinOpsTempFiles -Location UserTemp -Force -WhatIf

            $script:OldFile | Should -Exist
        }

        It 'Should use trash when UseTrash is specified' {
            $result = Clear-WinOpsTempFiles -Location UserTemp -UseTrash -Force -Confirm:$false

            $result.RemovedCount | Should -Be 1
            Should -Invoke Move-WinOpsToTrash -ModuleName TmpCleanup -Times 1 -Exactly
            $script:OldFile | Should -Exist -Because 'only the mocked trash may take the file'
        }

        It 'Should respect exclude patterns' {
            $kept = Join-Path $script:UserTemp 'important.tmp'
            $keptInFolder = Join-Path $script:UserTemp 'folder\important.tmp'
            New-AgedFile -Path $kept -Days 30
            New-AgedFile -Path $keptInFolder -Days 30
            Set-FolderAge -Path (Split-Path $keptInFolder -Parent) -Days 30

            $result = Clear-WinOpsTempFiles -Location UserTemp -ExcludePatterns 'important*' -Force -Confirm:$false

            $result.RemovedCount | Should -Be 1
            $script:OldFile | Should -Not -Exist
            $kept | Should -Exist
            $keptInFolder | Should -Exist
        }

        It 'Should keep new files inside an old folder' {
            $oldInFolder = Join-Path $script:UserTemp 'folder\old.tmp'
            $newInFolder = Join-Path $script:UserTemp 'folder\new.tmp'
            New-AgedFile -Path $oldInFolder -Days 30
            New-AgedFile -Path $newInFolder -Days 1
            Set-FolderAge -Path (Split-Path $newInFolder -Parent) -Days 30

            $null = Clear-WinOpsTempFiles -Location UserTemp -Force -Confirm:$false

            $newInFolder | Should -Exist
            $oldInFolder | Should -Not -Exist
        }

        It 'Should remove a folder when everything in it is old' {
            $oldInFolder = Join-Path $script:UserTemp 'folder\old.tmp'
            New-AgedFile -Path $oldInFolder -Days 30
            Set-FolderAge -Path (Split-Path $oldInFolder -Parent) -Days 30

            $null = Clear-WinOpsTempFiles -Location UserTemp -Force -Confirm:$false

            Split-Path $oldInFolder -Parent | Should -Not -Exist
        }

        It 'Should not treat brackets in a file name as a wildcard' {
            $bracketFile = Join-Path $script:UserTemp 'page[1].tmp'
            $otherFile = Join-Path $script:UserTemp 'page1.tmp'
            New-AgedFile -Path $bracketFile -Days 30
            New-AgedFile -Path $otherFile -Days 1

            $null = Clear-WinOpsTempFiles -Location UserTemp -Force -Confirm:$false

            Test-Path -LiteralPath $bracketFile | Should -Be $false
            Test-Path -LiteralPath $otherFile | Should -Be $true
        }

        It 'Should skip files that are in use' {
            $handle = [IO.File]::Open($script:OldFile, 'Open', 'Read', 'None')
            try {
                $result = Clear-WinOpsTempFiles -Location UserTemp -Force -Confirm:$false
            }
            finally {
                $handle.Dispose()
            }

            $result.SkippedCount | Should -Be 1
            $result.RemovedCount | Should -Be 0
            $script:OldFile | Should -Exist
        }

        It 'Should require elevation for system locations' {
            Mock -ModuleName TmpCleanup -CommandName 'Test-IsElevated' -MockWith { return $false }
            $systemFile = Join-Path $script:Root 'SystemTemp\old.tmp'
            New-AgedFile -Path $systemFile -Days 30

            $result = Clear-WinOpsTempFiles -Location SystemTemp -Force -Confirm:$false

            # Should skip due to lack of elevation
            $result | Should -BeNullOrEmpty -Because 'SystemTemp requires elevation'
            $systemFile | Should -Exist
        }

        It 'Should clean all locations when Location is All' {
            Mock -ModuleName TmpCleanup -CommandName 'Test-IsElevated' -MockWith { return $true }
            foreach ($key in $script:SavedPaths.Keys) {
                New-AgedFile -Path (Join-Path $script:Root "$key\ancient.tmp") -Days 200
            }

            $result = Clear-WinOpsTempFiles -Location All -Force -Confirm:$false

            $result.Count | Should -Be $script:SavedPaths.Count
            Get-ChildItem $script:Root -Recurse -Filter 'ancient.tmp' | Should -BeNullOrEmpty
        }
    }
}

Describe 'TmpCleanup Integration Tests' -Tag 'Integration', 'Module' {

    BeforeEach {
        # Create test temp directory
        $script:TestTempDir = Join-Path $TestDrive 'TestTemp'
        New-Item -Path $script:TestTempDir -ItemType Directory -Force | Out-Null

        # Create test files with different ages
        $oldFile = Join-Path $script:TestTempDir 'old.tmp'
        $newFile = Join-Path $script:TestTempDir 'new.tmp'

        Set-Content -Path $oldFile -Value 'old temp data'
        Set-Content -Path $newFile -Value 'new temp data'

        (Get-Item $oldFile).LastWriteTime = (Get-Date).AddDays(-30)
        (Get-Item $newFile).LastWriteTime = (Get-Date).AddDays(-2)
    }

    It 'Should count temp files correctly' {
        $count = (Get-ChildItem $script:TestTempDir -File).Count
        $count | Should -Be 2
    }

    It 'Should calculate total size correctly' {
        $size = (Get-ChildItem $script:TestTempDir -Recurse -File | Measure-Object -Property Length -Sum).Sum
        $size | Should -BeGreaterThan 0
    }

    It 'Should filter by age correctly' {
        $cutoffDate = (Get-Date).AddDays(-7)
        $oldFiles = Get-ChildItem $script:TestTempDir -File | Where-Object {
            $_.LastWriteTime -lt $cutoffDate
        }

        $oldFiles.Count | Should -Be 1
        $oldFiles[0].Name | Should -Be 'old.tmp'
    }
}
