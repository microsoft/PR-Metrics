# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubAppWriteProducer.ps1')

function Assert-GitHubCiPinCompilerReport
{
    param
    (
        [Parameter(Mandatory)] [string] $ReportJson,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $Diagnostics
    )

    $report = $ReportJson | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
    if ($report -isnot [array] -or $report.Count -ne 1 -or $report[0] -isnot [System.Collections.IDictionary] -or
        $report[0]['workflow'] -cne 'update-ci-dependencies.md' -or
        $report[0]['valid'] -isnot [bool] -or -not $report[0]['valid'] -or
        $report[0]['errors'] -isnot [array] -or $report[0]['errors'].Count -ne 0 -or
        $report[0]['warnings'] -isnot [array] -or $report[0]['warnings'].Count -ne 0)
    {
        throw 'The CI pin compiler did not return one clean, validated workflow result.'
    }

    $check = [char] 0x2713
    $bullet = [char] 0x2022
    $progress = @(
        "\A$check \.github[/\\]workflows[/\\]update-ci-dependencies\.md \([0-9.]+ [KM]?B\)\z",
        "\A$check Updated [1-9][0-9]* container image pin\(s\):\z",
        "\A  $bullet ghcr\.io/[a-z0-9_.:/-]+@sha256:[0-9a-f]{64}\z",
        '\Ai Updated container pins in actions-lock\.json\z'
    ) -join '|'
    foreach ($line in $Diagnostics)
    {
        if (-not [string]::IsNullOrWhiteSpace($line) -and $line -cnotmatch $progress)
        {
            throw 'The CI pin compiler emitted diagnostics that require review.'
        }
    }
}

function Get-GitHubCiPinCompilerAsset
{
    param
    (
        [Parameter(Mandatory)] [ValidatePattern('\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z')] [string] $Tag,
        [Parameter(Mandatory)] [ValidateSet('linux-amd64', 'windows-amd64.exe', IgnoreCase = $false)] [string] $AssetName
    )

    $release = Get-GitHubProducerApi -Path "repos/github/gh-aw/releases/tags/$Tag"
    if ($release['tag_name'] -cne $Tag -or
        $release['draft'] -isnot [bool] -or $release['draft'] -or
        $release['prerelease'] -isnot [bool] -or $release['prerelease'])
    {
        throw "The requested CI pin compiler is not a stable official release: $Tag."
    }

    $url = "https://github.com/github/gh-aw/releases/download/$Tag/$AssetName"
    $assets = @($release['assets'] | Where-Object { $_['name'] -ceq $AssetName })
    if ($assets.Count -ne 1 -or $assets[0]['digest'] -cnotmatch '\Asha256:[0-9a-f]{64}\z' -or
        ($assets[0]['size'] -isnot [long] -and $assets[0]['size'] -isnot [int]) -or
        $assets[0]['size'] -le 0 -or $assets[0]['size'] -gt 120MB -or $assets[0]['browser_download_url'] -cne $url)
    {
        throw 'The official CI pin compiler asset has no valid digest, size, or download URL.'
    }

    return [pscustomobject]@{
        Tag = $Tag
        Sha256 = $assets[0]['digest'].Substring(7)
        Size = $assets[0]['size']
        Url = $url
    }
}

function Invoke-GitHubCiPinCompiler
{
    param
    (
        [Parameter(Mandatory)] [string] $CompilerPath,
        [Parameter(Mandatory)] [object] $CompilerAsset,
        [Parameter(Mandatory)] [string] $WorkingDirectory
    )

    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $false
    $compiler = Get-Item -LiteralPath $CompilerPath
    if ($compiler -isnot [IO.FileInfo] -or $compiler.Length -ne $CompilerAsset.Size -or
        (Get-FileHash -LiteralPath $CompilerPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $CompilerAsset.Sha256)
    {
        throw 'The downloaded CI pin compiler does not match the official release size and digest.'
    }

    $diagnosticsPath = [IO.Path]::GetTempFileName()
    try
    {
        Push-Location -LiteralPath $WorkingDirectory
        try
        {
            $report = & $compiler.FullName compile update-ci-dependencies --strict --validate --no-check-update `
                --force-refresh-action-pins --force-refresh-container-pins --json 2> $diagnosticsPath
            if ($LASTEXITCODE -ne 0)
            {
                throw "The independent CI pin compiler failed with exit code $LASTEXITCODE."
            }
        }
        finally
        {
            Pop-Location
        }

        $diagnostics = @(Get-Content -LiteralPath $diagnosticsPath -Encoding utf8)
        Assert-GitHubCiPinCompilerReport -ReportJson ($report -join "`n") -Diagnostics $diagnostics
    }
    finally
    {
        Remove-Item -LiteralPath $diagnosticsPath
    }
}

function Assert-GitHubCiPinCompilerOutput
{
    param
    (
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Baseline,
        [Parameter(Mandatory)] [string] $WorkingDirectory,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Proposed
    )

    $paths = @('.github/workflows/update-ci-dependencies.lock.yml', '.github/aw/actions-lock.json')
    if ($Baseline.Count -ne $paths.Count -or @($Baseline.Keys | Where-Object { $_ -cnotin $paths }).Count -ne 0)
    {
        throw 'Independent pin compilation requires the two original generated files.'
    }

    foreach ($candidate in $Proposed)
    {
        if ($candidate.path -cnotin $paths)
        {
            throw 'The CI pin proposal contains an unexpected generated file.'
        }
    }

    foreach ($path in $paths)
    {
        $file = Join-Path -Path $WorkingDirectory -ChildPath $path
        $item = Get-Item -LiteralPath $file -ErrorAction Stop
        if ($item -isnot [IO.FileInfo] -or $item.Length -le 0 -or $item.Length -gt 4MB)
        {
            throw "Independent pin compilation produced an invalid generated file: $path."
        }

        $result = [Convert]::ToBase64String([IO.File]::ReadAllBytes($item.FullName))
        $matching = @($Proposed | Where-Object { $_.path -ceq $path })
        if (($result -ceq $Baseline[$path] -and $matching.Count -ne 0) -or
            ($result -cne $Baseline[$path] -and ($matching.Count -ne 1 -or $matching[0].contents -cne $result)))
        {
            throw "The proposed generated file differs from independent compiler output: $path."
        }
    }
}
