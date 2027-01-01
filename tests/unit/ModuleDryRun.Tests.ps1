BeforeAll {
    # bin/win-ops.ps1 runs a command when it is loaded, so take only the function
    $script:CliPath = Join-Path $PSScriptRoot '..' '..' 'bin' 'win-ops.ps1'
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:CliPath, [ref]$null, [ref]$null)
    $function = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Name -eq 'Resolve-WinOpsModuleDryRun'
        }, $true)
    . ([scriptblock]::Create($function.Extent.Text))
}

Describe 'Resolve-WinOpsModuleDryRun' {
    It 'previews when the module settings say dryRun: true' {
        $settings = '{ "dryRun": true }' | ConvertFrom-Json
        Resolve-WinOpsModuleDryRun -DryRun $false -Settings $settings | Should -BeTrue
    }

    It 'cleans when nothing asks for a preview' {
        Resolve-WinOpsModuleDryRun -DryRun $false -Settings $null | Should -BeFalse
        Resolve-WinOpsModuleDryRun -DryRun $false -Settings ('{ "ageInDays": 7 }' | ConvertFrom-Json) | Should -BeFalse
        Resolve-WinOpsModuleDryRun -DryRun $false -Settings ('{ "dryRun": false }' | ConvertFrom-Json) | Should -BeFalse
    }

    It 'never turns --dry-run off' {
        Resolve-WinOpsModuleDryRun -DryRun $true -Settings ('{ "dryRun": false }' | ConvertFrom-Json) | Should -BeTrue
    }

    It 'keeps ZombieKiller in preview with the shipped config' {
        $configPath = Join-Path $PSScriptRoot '..' '..' 'config' 'win-ops.json'
        $config = Get-Content $configPath -Raw | ConvertFrom-Json
        $zombie = $config.modules | Where-Object { $_.name -eq 'ZombieKiller' }
        Resolve-WinOpsModuleDryRun -DryRun $false -Settings $zombie.settings | Should -BeTrue
    }
}
