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
