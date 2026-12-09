# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..\GitHubCompletedRun.ps1')

function Get-GitHubProducerApi
{
    param([string] $Path, [switch] $Paginate)

    switch -Regex ($Path)
    {
        'created=2026-01-01T00:00:00Z\.\.2026-01-01T00:00:04Z'
        {
            if ($Paginate)
            {
                throw 'An over-limit window must be split before requesting more pages.'
            }

            return @{ total_count = 1000; workflow_runs = @() }
        }

        'created=2026-01-01T00:00:00Z\.\.2026-01-01T00:00:02Z.*&page=2$'
        {
            if (-not $Paginate)
            {
                throw 'The remaining pages must be fetched.'
            }

            return ,@(@{ total_count = 101; workflow_runs = @(@{ id = 101 }) })
        }

        'created=2026-01-01T00:00:00Z\.\.2026-01-01T00:00:02Z'
        {
            return @{ total_count = 101; workflow_runs = @(1..100 | ForEach-Object -Process { @{ id = $_ } }) }
        }

        'created=2026-01-01T00:00:02Z\.\.2026-01-01T00:00:04Z'
        {
            if ($Paginate -or $Path -match '&page=')
            {
                throw 'A one-page window must not request more pages.'
            }

            return @{ total_count = 1; workflow_runs = @(@{ id = 102 }) }
        }

        default { throw "Unexpected GitHub request: $Path" }
    }
}

$runs = @(Get-GitHubRunWindow -Workflow 'pr-automation.yml' -Start '2026-01-01T00:00:00Z' -End '2026-01-01T00:00:04Z')
if (($runs.id -join ',') -cne ((1..102) -join ','))
{
    throw 'Expected all runs from both halves in order, without fetching the first page twice.'
}

$env:BUILD_SOURCEBRANCH = 'refs/heads/main'
$env:BUILD_REPOSITORY_NAME = 'microsoft/PR-Metrics'
$env:SYSTEM_DEFINITIONID = '7'
$env:BUILD_BUILDID = '42'
$env:SYSTEM_ACCESSTOKEN = 'fixture'

function Invoke-FixtureRestMethod
{
    param([string] $Method, [string] $Body)

    if ($Method -ceq 'Post')
    {
        return @{ value = @(ConvertFrom-Json -InputObject $Body) }
    }

    return @{ value = $script:storedTags }
}

Set-Alias -Name Invoke-RestMethod -Value Invoke-FixtureRestMethod -Scope Script

$indexTag = 'github-actions-work-record-canary'
$firstTag = 'github-actions-attempt-canary-1'
$secondTag = 'github-actions-attempt-canary-2'
$script:storedTags = @($indexTag, $firstTag, $secondTag)
Invoke-OfficeWorkRecordCanary

foreach ($tagSet in @(@(), @($indexTag), @($indexTag, $firstTag, $secondTag, $secondTag)))
{
    $script:storedTags = $tagSet
    try
    {
        Invoke-OfficeWorkRecordCanary
        throw "The canary accepted an incomplete or duplicate tag set: $($tagSet -join ', ')."
    }
    catch
    {
        if ($_.Exception.Message -cnotlike 'Office did not retain exactly one commissioning tag *')
        {
            throw
        }
    }
}
