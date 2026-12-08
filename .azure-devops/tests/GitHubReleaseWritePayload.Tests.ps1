# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', '.github', 'workflow-scripts', 'GitHubReleaseWritePayload.ps1'
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf))
{
    throw 'The release write payload preparation is not implemented.'
}

. $scriptPath

$files = @(
    '.github/release-publish-trigger.txt'
    '.github/release-version.json'
    'README.md'
    'package.json'
    'package-lock.json'
    'src/task/Strings/resources.resjson/en-US/resources.resjson'
    'src/task/src/utilities/constants.ts'
    'src/task/task.json'
    'src/task/task.loc.json'
    'src/vss-extension.json'
)
$directory = [System.IO.Directory]::CreateTempSubdirectory('pr-metrics-release-test-').FullName
$source = Join-Path -Path $directory -ChildPath 'source'
$destination = Join-Path -Path $directory -ChildPath 'payload'
try
{
    [void] [System.IO.Directory]::CreateDirectory($source)
    foreach ($file in $files)
    {
        $path = Join-Path -Path $source -ChildPath $file
        [void] [System.IO.Directory]::CreateDirectory((Split-Path -Path $path -Parent))
        Set-Content -LiteralPath $path -Value "before: $file"
    }

    Set-Content -LiteralPath (Join-Path -Path $source -ChildPath '.github/release-publish-trigger.txt') -Value '1.8.5'
    Set-Content -LiteralPath (Join-Path -Path $source -ChildPath '.github/release-version.json') -Value '{"major":1,"minor":8,"patch":6}'
    Set-Content -LiteralPath (Join-Path -Path $source -ChildPath 'not-a-release-file.txt') -Value 'Must not be copied.'
    Set-Content -LiteralPath (Join-Path -Path $source -ChildPath 'package.json') -Value '{"version":"1.8.5"}'
    Set-Content -LiteralPath (Join-Path -Path $source -ChildPath 'package-lock.json') -Value '{"version":"1.8.5","packages":{"":{"version":"1.8.5"}}}'
    Set-Content -LiteralPath (Join-Path -Path $source -ChildPath 'src/vss-extension.json') -Value '{"version":"1.8.5"}'
    foreach ($file in @('src/task/task.json', 'src/task/task.loc.json'))
    {
        Set-Content -LiteralPath (Join-Path -Path $source -ChildPath $file) -Value '{"version":{"Major":1,"Minor":8,"Patch":5}}'
    }

    New-GitHubReleaseWritePayload -RepositoryDirectory $source -DestinationDirectory $destination -Version '1.8.5'
    $copied = @(Get-ChildItem -LiteralPath $destination -Recurse -File -Force)
    if ($copied.Count -ne 10 -or
        (Get-Content -LiteralPath (Join-Path -Path $destination -ChildPath '.github/release-publish-trigger.txt') -Raw).Trim() -cne '1.8.5')
    {
        throw 'The payload must contain all ten release files and the current version marker.'
    }

    Set-Content -LiteralPath (Join-Path -Path $source -ChildPath '.github/release-version.json') -Value '{"major":1,"minor":8,"patch":5}'
    try
    {
        New-GitHubReleaseWritePayload -RepositoryDirectory $source -DestinationDirectory "$destination-invalid" -Version '1.8.5'
        throw 'Expected an unchanged next release version to be rejected.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The next release version must be one patch ahead.')
        {
            throw
        }
    }
}
finally
{
    [System.IO.Directory]::Delete($directory, $true)
}

Write-Output -InputObject 'GitHub release write payload tests passed.'
