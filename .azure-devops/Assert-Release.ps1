# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

[CmdletBinding()]
param(
    [string]$RepositoryDirectory = (Split-Path -Path $PSScriptRoot -Parent)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($env:BUILD_SOURCEBRANCH -cne 'refs/heads/release/v1.8.5' -or $env:BUILD_REASON -cne 'Manual')
{
    throw 'This Marketplace retry requires a manual run on release/v1.8.5.'
}

if ($env:BUILD_REPOSITORY_NAME -ine 'microsoft/PR-Metrics')
{
    throw 'Marketplace publishing requires microsoft/PR-Metrics.'
}

$markerPath = Join-Path -Path $RepositoryDirectory -ChildPath '.github' -AdditionalChildPath 'release-publish-trigger.txt'
$version = (Get-Content -LiteralPath $markerPath -Raw).Trim()
if ($version -cne '1.8.5')
{
    throw 'This Marketplace retry requires release marker 1.8.5.'
}

foreach ($file in @('package.json', 'package-lock.json', 'src\vss-extension.json', 'src\task\task.json', 'src\task\task.loc.json'))
{
    $manifest = Get-Content -LiteralPath (Join-Path -Path $RepositoryDirectory -ChildPath $file) -Raw |
        ConvertFrom-Json -AsHashtable
    $manifestVersion = $manifest['version']
    if ($file -in @('src\task\task.json', 'src\task\task.loc.json'))
    {
        $manifestVersion = '{0}.{1}.{2}' -f $manifestVersion['Major'], $manifestVersion['Minor'], $manifestVersion['Patch']
    }

    if ($manifestVersion -cne $version)
    {
        throw "$file version does not match release marker '$version'."
    }

    if ($file -eq 'package-lock.json' -and $manifest['packages']['']['version'] -cne $version)
    {
        throw "package-lock.json root package version does not match release marker '$version'."
    }
}

Write-Output -InputObject "Validated Marketplace release $version from release/v1.8.5."
