# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryDirectory = Join-Path -Path $PSScriptRoot -ChildPath '../..'
$markerPath = Join-Path -Path $repositoryDirectory -ChildPath '.github/release-publish-trigger.txt'
$version = (Get-Content -LiteralPath $markerPath -Raw).Trim()
if ($version -cnotmatch '\A(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2}\z')
{
    throw 'The release marker must contain one stable version in Major.Minor.Patch format.'
}

$tasks = @('src/task/task.json', 'src/task/task.loc.json')
foreach ($file in @('package.json', 'package-lock.json', 'src/vss-extension.json') + $tasks)
{
    $manifest = Get-Content -LiteralPath (Join-Path -Path $repositoryDirectory -ChildPath $file) -Raw |
        ConvertFrom-Json -AsHashtable
    $manifestVersion = $manifest['version']
    if ($file -in $tasks)
    {
        $parts = foreach ($key in 'Major', 'Minor', 'Patch')
        {
            if ($manifestVersion[$key] -isnot [long])
            {
                throw "$file version component '$key' must be an integer."
            }

            $manifestVersion[$key]
        }

        $manifestVersion = $parts -join '.'
    }

    if (-not [object]::Equals($version, $manifestVersion))
    {
        throw "$file version does not match release marker '$version'."
    }

    if ($file -eq 'package-lock.json' -and -not [object]::Equals($version, $manifest['packages']['']['version']))
    {
        throw "package-lock.json root package version does not match release marker '$version'."
    }
}

Write-Output -InputObject $version
