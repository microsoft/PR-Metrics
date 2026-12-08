# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'OfficePullRequestDispatch.ps1')

$env:BUILD_REPOSITORY_NAME = 'microsoft/PR-Metrics'
$env:BUILD_SOURCEBRANCH = 'refs/heads/main'
$env:BUILD_BUILDID = '91'
$env:SYSTEM_COLLECTIONURI = 'https://dev.azure.com/office/'
$env:SYSTEM_TEAMPROJECTID = 'e853b87d-318c-4879-bedc-5855f3483b54'
$script:source = [pscustomobject]@{
    Valid = $true
    Repository = [pscustomobject]@{ id = 309438703L }
    Run = [pscustomobject]@{ head_sha = 'a' * 40 }
}
$script:jobs = @()
$script:sent = @()

function Get-AutomationSource
{
    param([long] $RunId, [int] $RunAttempt)

    if ($RunId -ne 150 -or $RunAttempt -ne 2)
    {
        throw 'Expected to verify the exact Build attempt.'
    }

    return $script:source
}

function Get-AutomationPage
{
    param([string] $Path, [string] $Property)

    if ($Path -cne 'repos/microsoft/PR-Metrics/actions/runs/150/attempts/2/jobs' -or $Property -cne 'jobs')
    {
        throw 'Expected to check the exact attempt for a legacy status publisher.'
    }

    return $script:jobs
}

function Invoke-AutomationWriteApi
{
    param([string] $Path, [string] $Method, [object] $Body)

    if ($Path -cne 'repos/microsoft/PR-Metrics/dispatches' -or $Method -cne 'POST')
    {
        throw 'Office may only request status publication through the fixed repository dispatch.'
    }

    $script:sent += $Body
}

Send-OfficePullRequestResult -RunId 150 -RunAttempt 2 -CommitState 'failure' -ApprovalState 'error'
$actual = $script:sent[0]
if ($actual.event_type -cne 'pr-metrics-office-pr-result' -or $actual.client_payload.Count -ne 6 -or
    $actual.client_payload.sourceRunId -ne 150 -or $actual.client_payload.sourceRunAttempt -ne 2 -or
    $actual.client_payload.sourceSha -cne ('a' * 40) -or $actual.client_payload.officeBuildId -ne 91 -or
    $actual.client_payload.commitState -cne 'failure' -or $actual.client_payload.approvalState -cne 'error')
{
    throw 'The authenticated status result must identify the exact Build SHA, attempt, and Office run.'
}

$script:jobs = @([pscustomobject]@{ name = 'Commit Changes' })
Send-OfficePullRequestResult -RunId 150 -RunAttempt 2 -CommitState 'pending' -ApprovalState 'pending'
$script:jobs = @()
$script:source.Valid = $false
Send-OfficePullRequestResult -RunId 150 -RunAttempt 2 -CommitState 'pending' -ApprovalState 'pending'
if ($script:sent.Count -ne 1)
{
    throw 'Legacy and unauthorized Build attempts must not receive Office statuses.'
}

Write-Output -InputObject 'Office pull request dispatch tests passed.'
