# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'OfficePullRequestPrepare.ps1')

$env:GITHUB_REPOSITORY = 'microsoft/PR-Metrics'
$script:currentAttempt = 2
$script:approvalContext = [pscustomobject]@{
    Applicable = $true; PatchReady = $true; ProducerAttempt = 1; RecoveredSha = ''
    Repository = @{ id = 309438703L }; PullRequest = @{ number = 123L }
    Run = [pscustomobject]@{ id = 150L; run_attempt = 2; head_sha = 'a' * 40 }
    Producer = [pscustomobject]@{
        started_at = [DateTimeOffset]::Parse('2026-12-04T10:00:00Z')
        completed_at = [DateTimeOffset]::Parse('2026-12-04T10:00:15Z')
    }
}
$script:downloaded = 0

function Invoke-GitHubApi
{
    param([string] $Path)

    if ($Path -cne 'repos/microsoft/PR-Metrics/actions/runs/150')
    {
        throw 'Expected to check the latest Build attempt before preparing.'
    }

    return [pscustomobject]@{ id = 150L; run_attempt = $script:currentAttempt; status = 'completed' }
}

function Get-PullRequestAutomationContext
{
    param([long] $RunId, [int] $RunAttempt)

    if ($RunId -ne 150 -or $RunAttempt -ne 2)
    {
        throw 'Preparation must bind the exact discovered Build attempt.'
    }

    return $script:approvalContext
}

function Get-AutomationArtifact
{
    param([long] $RunId, [string] $Name, [string] $HeadSha, [object] $StartedAt, [object] $CompletedAt, [string] $EntryName)

    if ($RunId -ne 150 -or $Name -cne 'generated-changes-v2-1' -or $HeadSha -cne ('a' * 40) -or
        $EntryName -cne 'generated-changes.patch' -or $StartedAt -ne $script:approvalContext.Producer.started_at -or
        $CompletedAt -ne $script:approvalContext.Producer.completed_at)
    {
        throw 'Prepare must reuse the exact verified producer for a partial rerun.'
    }

    $script:downloaded++
    return [pscustomobject]@{ Available = $true; Bytes = [byte[]] @(65, 66, 67) }
}

$result = Get-OfficePullRequestWork -RunId 150 -RunAttempt 2
if (-not $result.Applicable -or -not $result.PatchReady -or -not $result.HasChanges -or
    [Convert]::ToHexString($result.PatchBytes) -cne '414243')
{
    throw 'The verified Build attempt must produce the exact generated patch data.'
}

$script:currentAttempt = 3
$result = Get-OfficePullRequestWork -RunId 150 -RunAttempt 2
if ($result.Applicable -or $result.PatchReady -or $script:downloaded -ne 1)
{
    throw 'A superseded Build attempt must not download or use patch data.'
}

$script:currentAttempt = 2
$script:approvalContext.RecoveredSha = 'b' * 40
$result = Get-OfficePullRequestWork -RunId 150 -RunAttempt 2
if (-not $result.Applicable -or -not $result.PatchReady -or $result.HasChanges -or
    $result.RecoveredSha -cne ('b' * 40) -or $script:downloaded -ne 1)
{
    throw 'A reconciled generated commit must be reusable without another patch download or write.'
}

$script:approvalContext.RecoveredSha = ''
$script:approvalContext.PatchReady = $false
$result = Get-OfficePullRequestWork -RunId 150 -RunAttempt 2
if (-not $result.Applicable -or $result.PatchReady -or $script:downloaded -ne 1)
{
    throw 'A missing producer must remain distinct from an inapplicable Build attempt.'
}

function Get-PullRequestGeneratedChangeSet
{
    param([string] $SourceSha, [string] $PatchPath)

    if ($SourceSha -cne ('a' * 40) -or [Convert]::ToHexString([IO.File]::ReadAllBytes($PatchPath)) -cne '414243')
    {
        throw 'Intent must be computed from the exact verified original patch.'
    }

    return @{ TreeSha = 'c' * 40; Paths = @('dist/index.mjs') }
}

function Get-PullRequestApprovalEligibility
{
    param([object] $Context)

    return @{ Eligible = $true }
}

$script:approvalContext.PatchReady = $true
$result = Get-OfficePullRequestWork -RunId 150 -RunAttempt 2
$destination = [IO.Path]::GetTempFileName()
try
{
    $job = '39ac7782-8856-4b79-bc1d-72219717b33f'
    $sha = Write-OfficeGeneratedIntent -Work $result -Destination $destination -BuildId 91 -JobId $job -JobAttempt 2
    $intent = Get-Content -LiteralPath $destination -Raw | ConvertFrom-Json -AsHashtable
    if ($sha -cne ('c' * 40) -or $intent['treeSha'] -cne $sha -or $intent['schemaVersion'] -ne 3 -or
        $intent['repositoryId'] -ne 309438703L -or $intent['pullRequestNumber'] -ne 123L -or
        $intent['sourceRunId'] -ne 150L -or $intent['sourceRunAttempt'] -ne 2 -or $intent['parentSha'] -cne ('a' * 40) -or
        $intent['officeBuildId'] -ne 91 -or $intent['officeJobId'] -cne $job -or $intent['officeJobAttempt'] -ne 2 -or
        -not $intent['dependabotEligible'] -or $intent.Contains('generatedSha'))
    {
        throw 'The pre-write proof must bind one expected tree and trusted Office and GitHub identities without claiming a commit.'
    }
}
finally
{
    [IO.File]::Delete($destination)
}

Write-Output -InputObject 'Office pull request preparation tests passed.'
