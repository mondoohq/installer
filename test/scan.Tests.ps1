# Copyright Mondoo, Inc. 2025, 2026
# SPDX-License-Identifier: BUSL-1.1

# Pester v5 tests for mdm-scripts/windows/scan.ps1.
#
# The script runs unattended from a scheduled task, and a bare `cnspec scan` can
# exit 0 without scanning anything: cnspec 12 and earlier do not pick a default
# target once the `os` provider on the machine is version 14 or later. The script
# therefore has to name the target itself.

BeforeAll {
    $path = (Resolve-Path (Join-Path $PSScriptRoot '..' 'mdm-scripts' 'windows' 'scan.ps1')).Path
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)

    # The argument list of every `& $program @("scan", ...)` call.
    $script:ScanCalls = @($ast.FindAll({
                param($n) $n -is [System.Management.Automation.Language.ArrayLiteralAst] -and
                $n.Elements[0].Value -eq 'scan'
            }, $true))
}

Describe 'scan.ps1' {
    It 'runs a scan' {
        $ScanCalls.Count | Should -BeGreaterThan 0
    }

    It 'names the local target in every scan call' {
        foreach ($call in $ScanCalls) {
            $call.Elements[1].Value | Should -Be 'local' -Because $call.Extent.Text
        }
    }
}
