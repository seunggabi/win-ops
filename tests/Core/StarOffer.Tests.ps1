#Requires -Modules Pester

BeforeAll {
    # install.ps1 runs the installer when executed, so load only its function definitions
    $installScript = Join-Path $PSScriptRoot "..\..\install.ps1"
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($installScript, [ref]$null, [ref]$null)
    $functions = $ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -in @('Test-WinOpsInteractiveSession', 'Invoke-WinOpsStarOffer')
    }, $true)
    foreach ($function in $functions) {
        . ([scriptblock]::Create($function.Extent.Text))
    }

    $script:OriginalNoStar = $env:WIN_OPS_NO_STAR
    $script:GhCalls = [System.Collections.Generic.List[string]]::new()
    $script:CheckExit = 0
    $script:CheckOutput = ''
    $script:PutExit = 0

    # Stand-in for the gh CLI; the real one is never invoked
    function gh {
        $script:GhCalls.Add(($args -join ' '))
        if ($args -contains 'PUT') {
            $global:LASTEXITCODE = $script:PutExit
            return
        }
        $global:LASTEXITCODE = $script:CheckExit
        if ($script:CheckOutput) { $script:CheckOutput }
    }
}

AfterAll {
    $env:WIN_OPS_NO_STAR = $script:OriginalNoStar
    Remove-Item Function:\gh -ErrorAction SilentlyContinue
}

Describe "Install Script - Invoke-WinOpsStarOffer" {
    BeforeEach {
        $env:WIN_OPS_NO_STAR = $null
        $script:GhCalls.Clear()
        $script:CheckExit = 1
        $script:CheckOutput = 'gh: Not Found (HTTP 404)'
        $script:PutExit = 0
        # TestDrive is shared by all tests in the Describe, so each test needs its own marker
        $script:Marker = Join-Path $TestDrive "$([guid]::NewGuid().ToString('N'))\win-ops\star-offered"

        Mock Test-WinOpsInteractiveSession { $true }
        Mock Read-Host { 'y' }
        Mock Write-Host { }
    }

    It "Prints nothing when the repo is already starred, and writes the marker" {
        $script:CheckExit = 0
        $script:CheckOutput = ''

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
        $script:GhCalls.Count | Should -Be 1
        $script:GhCalls | Should -Not -Contain 'api --hostname github.com -X PUT user/starred/seunggabi/win-ops'
        Test-Path $script:Marker | Should -BeTrue
    }

    It "Stars exactly once when not starred and the answer is y" {
        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        Should -Invoke Read-Host -Times 1 -Exactly
        @($script:GhCalls | Where-Object { $_ -match '-X PUT' }).Count | Should -Be 1
        $script:GhCalls | Should -Contain 'api --hostname github.com -X PUT user/starred/seunggabi/win-ops'
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -match 'Thank you' }
        Test-Path $script:Marker | Should -BeTrue
    }

    It "Accepts Yes with leading whitespace, case-insensitively" {
        Mock Read-Host { '  YES' }

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        @($script:GhCalls | Where-Object { $_ -match '-X PUT' }).Count | Should -Be 1
    }

    It "Does not star when not starred and the answer is Enter" {
        Mock Read-Host { '' }

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        Should -Invoke Read-Host -Times 1 -Exactly
        @($script:GhCalls | Where-Object { $_ -match '-X PUT' }).Count | Should -Be 0
        Test-Path $script:Marker | Should -BeTrue
    }

    It "Does not star on any answer other than y" {
        Mock Read-Host { 'no' }

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        @($script:GhCalls | Where-Object { $_ -match '-X PUT' }).Count | Should -Be 0
    }

    It "Counts a failing Read-Host as no" {
        Mock Read-Host { throw 'no console' }

        { Invoke-WinOpsStarOffer -MarkerPath $script:Marker } | Should -Not -Throw

        @($script:GhCalls | Where-Object { $_ -match '-X PUT' }).Count | Should -Be 0
    }

    It "Prints the link when the star request fails" {
        $script:PutExit = 1

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -match 'https://github.com/seunggabi/win-ops' }
        Should -Invoke Write-Host -Times 0 -Exactly -ParameterFilter { $Object -match 'Thank you' }
    }

    It "Prints the link and does not ask when gh is missing" {
        Mock Get-Command { $null } -ParameterFilter { $Name -eq 'gh' }

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        $script:GhCalls.Count | Should -Be 0
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -match 'https://github.com/seunggabi/win-ops' }
        Test-Path $script:Marker | Should -BeTrue
    }

    It "Prints the link and does not ask when the check fails without a 404" {
        $script:CheckExit = 1
        $script:CheckOutput = 'gh: To use GitHub CLI, run: gh auth login'

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -match 'https://github.com/seunggabi/win-ops' }
        @($script:GhCalls | Where-Object { $_ -match '-X PUT' }).Count | Should -Be 0
        Test-Path $script:Marker | Should -BeTrue
    }

    It "Does not call gh on a second run" {
        Invoke-WinOpsStarOffer -MarkerPath $script:Marker
        $script:GhCalls.Clear()

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        $script:GhCalls.Count | Should -Be 0
        Should -Invoke Read-Host -Times 1 -Exactly
    }

    It "Does nothing when WIN_OPS_NO_STAR is set" {
        $env:WIN_OPS_NO_STAR = '1'

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        $script:GhCalls.Count | Should -Be 0
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
        Test-Path $script:Marker | Should -BeFalse
    }

    It "Does nothing in a non-interactive session" {
        Mock Test-WinOpsInteractiveSession { $false }

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        $script:GhCalls.Count | Should -Be 0
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
        Test-Path $script:Marker | Should -BeFalse
    }

    It "Preserves LASTEXITCODE" {
        $global:LASTEXITCODE = 7

        Invoke-WinOpsStarOffer -MarkerPath $script:Marker

        $global:LASTEXITCODE | Should -Be 7
    }
}
