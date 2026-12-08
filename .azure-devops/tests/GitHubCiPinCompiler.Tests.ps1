# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubCiPinCompiler.ps1')

$report = '[{"workflow":"update-ci-dependencies.md","valid":true,"errors":[],"warnings":[],"compiled_file":"/scratch/.github/workflows/update-ci-dependencies.lock.yml"}]'
$progress = "$([char] 0x2713) .github/workflows/update-ci-dependencies.md (149.0 KB)"
Assert-GitHubCiPinCompilerReport -ReportJson $report -Diagnostics @(
    ''
    "$([char] 0x2713) Updated 1 container image pin(s):"
    "  $([char] 0x2022) ghcr.io/example/image:v1@sha256:$('c' * 64)"
    'i Updated container pins in actions-lock.json'
    $progress
)

try
{
    Assert-GitHubCiPinCompilerReport -ReportJson $report -Diagnostics @(
        '.github/workflows/update-ci-dependencies.md: warning: safe update mode detected unapproved changes',
        $progress
    )
    throw 'The clean JSON report concealed a compiler approval warning.'
}
catch
{
    if ($_.Exception.Message -cne 'The CI pin compiler emitted diagnostics that require review.')
    {
        throw
    }
}

try
{
    Assert-GitHubCiPinCompilerReport -ReportJson $report.Replace('"errors":[]', '"errors":["Validation failed."]') -Diagnostics @()
    throw 'A rejected compile report was accepted.'
}
catch
{
    if ($_.Exception.Message -cne 'The CI pin compiler did not return one clean, validated workflow result.')
    {
        throw
    }
}

$script:compilerDigest = 'sha256:' + ('a' * 64)
function Get-GitHubProducerApi
{
    param([string] $Path)

    if ($Path -cne 'repos/github/gh-aw/releases/tags/v1.0.1')
    {
        throw 'Expected to use the exact official compiler release metadata.'
    }

    return @{
        tag_name = 'v1.0.1'; draft = $false; prerelease = $false
        assets = @(
            @{ name = 'linux-amd64'; digest = $script:compilerDigest; size = 49MB
                browser_download_url = 'https://github.com/github/gh-aw/releases/download/v1.0.1/linux-amd64' },
            @{ name = 'windows-amd64.exe'; digest = 'sha256:' + ('b' * 64); size = 50MB
                browser_download_url = 'https://github.com/github/gh-aw/releases/download/v1.0.1/windows-amd64.exe' }
        )
    }
}

$asset = Get-GitHubCiPinCompilerAsset -Tag 'v1.0.1' -AssetName 'linux-amd64'
if ($asset.Sha256 -cne ('a' * 64) -or $asset.Size -ne 49MB -or
    $asset.Url -cne 'https://github.com/github/gh-aw/releases/download/v1.0.1/linux-amd64')
{
    throw 'Expected the release digest and URL for the exact compiler platform.'
}

$script:compilerDigest = ''
try
{
    $null = Get-GitHubCiPinCompilerAsset -Tag 'v1.0.1' -AssetName 'linux-amd64'
    throw 'A compiler executable without a published digest was accepted.'
}
catch
{
    if ($_.Exception.Message -cne 'The official CI pin compiler asset has no valid digest, size, or download URL.')
    {
        throw
    }
}

$scratch = [IO.Directory]::CreateTempSubdirectory('pr-metrics-pin-output-')
try
{
    $generated = '.github/workflows/update-ci-dependencies.lock.yml'
    $actions = '.github/aw/actions-lock.json'
    $before = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('original lock'))
    $after = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('regenerated lock'))
    $baseline = @{ $generated = $before; $actions = $before }
    foreach ($path in @($generated, $actions))
    {
        $file = Join-Path -Path $scratch.FullName -ChildPath $path
        [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
        $content = if ($path -ceq $generated) { $after } else { $before }
        [IO.File]::WriteAllBytes($file, [Convert]::FromBase64String($content))
    }

    $matching = @(@{ path = $generated; contents = $after })
    Assert-GitHubCiPinCompilerOutput -Baseline $baseline -WorkingDirectory $scratch.FullName -Proposed $matching
    foreach ($invalid in @(@{ path = $generated; contents = $before }, @{ path = $actions; contents = $after }))
    {
        try
        {
            Assert-GitHubCiPinCompilerOutput -Baseline $baseline -WorkingDirectory $scratch.FullName -Proposed @($invalid)
            throw 'The independent compiler did not generate the proposed changes.'
        }
        catch
        {
            if ($_.Exception.Message -cnotlike '*differs from independent compiler output*')
            {
                throw
            }
        }
    }
}
finally
{
    $scratch.Delete($true)
}

Write-Output -InputObject 'GitHub CI pin compiler tests passed.'
