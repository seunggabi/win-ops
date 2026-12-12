#Requires -Modules Pester

BeforeAll {
    # Load and run under the settings install.ps1 itself uses
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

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
}

AfterAll {
    $env:WIN_OPS_NO_STAR = $script:OriginalNoStar
}

Describe "Install Script - Invoke-WinOpsStarOffer" {
    BeforeAll {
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
        Remove-Item Function:\gh -ErrorAction SilentlyContinue
    }

    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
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

    It "Does nothing, calls no gh and asks nothing when the marker cannot be written" {
        $blocker = Join-Path $TestDrive 'not-a-directory'
        Set-Content -LiteralPath $blocker -Value 'x'
        $unwritable = Join-Path $blocker 'win-ops\star-offered'

        { Invoke-WinOpsStarOffer -MarkerPath $unwritable } | Should -Not -Throw

        $script:GhCalls.Count | Should -Be 0
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
    }

    It "Does not throw when LOCALAPPDATA is unset and no marker path is given" {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $null
            { Invoke-WinOpsStarOffer } | Should -Not -Throw
        } finally {
            $env:LOCALAPPDATA = $saved
        }
        $script:GhCalls.Count | Should -Be 0
    }
}

Describe "Install Script - Invoke-WinOpsStarOffer with a real native gh" -Skip:($env:OS -ne 'Windows_NT') {
    # A gh.cmd shim first on PATH writes to stderr and sets a real exit code, so the
    # script's `2>&1` capture runs against genuine native stderr. The shim never talks to GitHub.
    BeforeAll {
        $script:OriginalPath = $env:PATH
        $script:ShimDir = Join-Path $TestDrive 'shim'
        New-Item -Path $script:ShimDir -ItemType Directory -Force | Out-Null
        $shim = @(
            '@echo off'
            '>>"%WINOPS_TEST_GH_LOG%" echo %*'
            'echo %* | findstr /C:"PUT" >nul'
            'if not errorlevel 1 exit /b 0'
            '>&2 echo %WINOPS_TEST_GH_ERR%'
            'exit /b %WINOPS_TEST_GH_EXIT%'
        )
        Set-Content -LiteralPath (Join-Path $script:ShimDir 'gh.cmd') -Value $shim -Encoding ASCII
        $env:PATH = "$script:ShimDir;$script:OriginalPath"
        $script:ShimLog = Join-Path $TestDrive 'gh-calls.log'
    }

    AfterAll {
        $env:PATH = $script:OriginalPath
        foreach ($name in 'WINOPS_TEST_GH_LOG', 'WINOPS_TEST_GH_ERR', 'WINOPS_TEST_GH_EXIT') {
            Remove-Item "Env:\$name" -ErrorAction SilentlyContinue
        }
    }

    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $env:WIN_OPS_NO_STAR = $null
        if (Test-Path $script:ShimLog) { Remove-Item $script:ShimLog -Force }
        $env:WINOPS_TEST_GH_LOG = $script:ShimLog
        $script:Marker = Join-Path $TestDrive "$([guid]::NewGuid().ToString('N'))\win-ops\star-offered"

        Mock Test-WinOpsInteractiveSession { $true }
        Mock Read-Host { 'y' }
        Mock Write-Host { }
    }

    It "Recognizes a 404 on stderr as not starred and stars once on y" {
        $env:WINOPS_TEST_GH_EXIT = '1'
        $env:WINOPS_TEST_GH_ERR = 'gh: Not Found (HTTP 404)'

        { Invoke-WinOpsStarOffer -MarkerPath $script:Marker } | Should -Not -Throw

        Should -Invoke Read-Host -Times 1 -Exactly
        $calls = @(Get-Content -LiteralPath $script:ShimLog)
        $calls.Count | Should -Be 2
        @($calls | Where-Object { $_ -match '-X PUT' }).Count | Should -Be 1
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -match 'Thank you' }
    }

    It "Treats a non-404 stderr failure as no offer and prints the link" {
        $env:WINOPS_TEST_GH_EXIT = '4'
        $env:WINOPS_TEST_GH_ERR = 'gh: To use GitHub CLI, run: gh auth login'

        { Invoke-WinOpsStarOffer -MarkerPath $script:Marker } | Should -Not -Throw

        Should -Invoke Read-Host -Times 0 -Exactly
        $calls = @(Get-Content -LiteralPath $script:ShimLog)
        $calls.Count | Should -Be 1
        @($calls | Where-Object { $_ -match '-X PUT' }).Count | Should -Be 0
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -match 'https://github.com/seunggabi/win-ops' }
        Test-Path $script:Marker | Should -BeTrue
    }
}

Describe "Install Script - Test-WinOpsInteractiveSession" {
    It "Returns false when the host was started with <Arg>" -ForEach @(
        @{ Arg = '-NonInteractive' }
        @{ Arg = '-noninteractive' }
        @{ Arg = '-NonI' }
    ) {
        Test-WinOpsInteractiveSession -CommandLineArgs @('pwsh.exe', '-NoLogo', $Arg) | Should -BeFalse
    }
}
