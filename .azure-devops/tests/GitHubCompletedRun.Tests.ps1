# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubCompletedRun.ps1')

$after = [DateTimeOffset]::Parse('2026-12-01T00:00:00Z')
$active = @{ id = 100L; run_attempt = 1L; status = 'in_progress'; conclusion = $null; event = 'pull_request'; head_branch = 'candidate'; updated_at = '2026-12-04T00:00:00Z' }
$active.repository = @{ id = 309438703L }
$active.head_repository = @{ id = 309438703L }
$complete = $active.Clone()
$complete.status = 'completed'
$complete.conclusion = 'failure'
$retry = $complete.Clone()
$retry.run_attempt = 2L
$previous = $complete.Clone()
$previous.id = 99L
$previous.updated_at = '2026-11-30T00:00:00Z'
$fork = $complete.Clone()
$fork.id = 101L
$fork.head_repository = @{ id = 123456L }
$runs = @($active, $complete, $retry, $previous, $fork)

$result = @(Select-GitHubCompletedRun -Operation 'pr-automation' -Runs $runs -After $after -Processed @('pr-automation-100-1'))
if ($result.Count -ne 1 -or $result[0].Key -cne 'pr-automation-100-2' -or
    $result[0].Conclusion -cne 'failure')
{
    throw 'Only the unprocessed completed attempt should be queued, even if a separate Build job failed.'
}

$result = @(Select-GitHubCompletedRun -Operation 'github-release' -Runs $runs -After $after -Processed @())
if ($result.Count -ne 0)
{
    throw 'A completed pull request event cannot become a GitHub release.'
}

function Get-GitHubProducerApi
{
    param([string] $Path, [switch] $Paginate)

    if (-not $Paginate -or $Path -cnotlike 'repos/microsoft/PR-Metrics/actions/workflows/build.yml/runs?*status=completed*')
    {
        throw 'Discovery must fetch only the fixed workflow by completed run.'
    }

    return @{ total_count = 3; workflow_runs = @($complete, $retry, $previous) }
}

$result = @(Find-GitHubCompletedRun -Operation 'pr-automation' -After $after -Processed @('pr-automation-100-1'))
if ($result.Count -ne 1 -or $result[0].Key -cne 'pr-automation-100-2' -or $result[0].HeadBranch -cne 'candidate')
{
    throw 'The enumerator must return only the unprocessed, completed Build attempt.'
}

foreach ($invoke in @(
        { Select-GitHubCompletedRun -Operation 'PR-Automation' -Runs $runs -After $after -Processed @() },
        { Find-GitHubCompletedRun -Operation 'PR-Automation' -After $after -Processed @() }
    ))
{
    $rejected = $false
    try
    {
        $null = & $invoke
    }
    catch [System.Management.Automation.ParameterBindingException]
    {
        $rejected = $true
    }

    if (-not $rejected)
    {
        throw 'Discovery must reject mixed-case operations before applying repository filters.'
    }
}

$matrix = ConvertTo-OfficeGitHubRunMatrix -Runs $result -Limit 10
if ($matrix['Run_100_2']['runId'] -cne '100' -or
    $matrix['Run_100_2']['runAttempt'] -cne '2' -or
    $matrix['Run_100_2']['conclusion'] -cne 'failure')
{
    throw 'The bounded ADO matrix must preserve the discovered run and attempt.'
}

$empty = ConvertTo-OfficeGitHubRunMatrix -Runs @() -Limit 10
if ($empty.Count -ne 1 -or $empty['NoWork']['runId'] -cne '0')
{
    throw 'An empty matrix must have a single explicitly skipped job.'
}

$retryLabels = @('retry-pr-automation-100-1', 'retry-pr-automation-100-1', 'retry-pr-automation-100-2')
$candidates = @(
    [pscustomobject]@{ RunId = 100L; RunAttempt = 1L; Key = 'pr-automation-100-1' }
    [pscustomobject]@{ RunId = 100L; RunAttempt = 2L; Key = 'pr-automation-100-2' }
    [pscustomobject]@{ RunId = 101L; RunAttempt = 1L; Key = 'pr-automation-101-1' }
)
$selected = Select-OfficeGitHubAttempt -Runs $candidates -RetryTags $retryLabels
if ($selected.Key -cne 'pr-automation-101-1')
{
    throw 'Repeated Office failures must not block untried Build attempts.'
}

$selected = Select-OfficeGitHubAttempt -Runs $candidates[0..1] -RetryTags $retryLabels
if ($selected.Key -cne 'pr-automation-100-2')
{
    throw 'Retry attempts must progress in order of fewest prior retries.'
}

$pinRuns = @(
    [pscustomobject]@{ RunId = 200L; RunAttempt = 1L; Key = 'ci-pins-200-1'; Conclusion = 'success' }
    [pscustomobject]@{ RunId = 201L; RunAttempt = 1L; Key = 'ci-pins-201-1'; Conclusion = 'success' }
)
$selected = Select-OfficeGitHubAttempt -Runs $pinRuns -RetryTags @('retry-ci-pins-200-1')
if ($selected.Key -cne 'ci-pins-201-1')
{
    throw 'Repeated pin consumption failures must not block a newer proposal.'
}

$failedPins = @(200..210 | ForEach-Object -Process {
    [pscustomobject]@{ RunId = [long] $_; RunAttempt = 1L; Key = "ci-pins-$_-1"; Conclusion = 'failure' }
})
$firstPoll = @(Select-OfficeGitHubAttempt -Runs $failedPins -RetryTags @() -Limit 10)
if ($firstPoll.Count -ne 10 -or $firstPoll[-1].Key -cne 'ci-pins-209-1')
{
    throw 'The first poll must inspect at most ten failed producers.'
}

$examined = @($firstPoll | ForEach-Object -Process { "retry-$($_.Key)" })
$nextPoll = @(Select-OfficeGitHubAttempt -Runs $failedPins -RetryTags $examined -Limit 10)
if ($nextPoll.Count -ne 10 -or $nextPoll[0].Key -cne 'ci-pins-210-1')
{
    throw 'The next poll must inspect the previously hidden producer before retrying examined producers.'
}

function Get-OfficeAutomationBuildPage
{
    param([string] $Query)

    if ($Query -cnotlike '*definitions=512*' -or $env:SYSTEM_ACCESSTOKEN -cne 'fixture-token')
    {
        throw 'Azure tags must be read from only this protected definition using the built-in job token.'
    }

    if ($Query -cnotmatch '[?&]tagFilters=github-actions-work-record&')
    {
        throw 'Discovery must exclude Office runs that recorded no GitHub work.'
    }

    if ($Query -clike '*continuationToken=next*')
    {
        return @{ Builds = @(@{ tags = @('ci-pins-123-2') }); Next = $null }
    }

    return @{ Builds = @(@{ tags = @('pr-automation-100-1', 'retry-pr-automation-100-2', 'unrelated') }); Next = 'next' }
}

$priorToken = $env:SYSTEM_ACCESSTOKEN
$priorDefinition = $env:SYSTEM_DEFINITIONID
$priorBuild = $env:BUILD_BUILDID
$priorBranch = $env:BUILD_SOURCEBRANCH
$priorRepository = $env:BUILD_REPOSITORY_NAME
$script:recordedTag = $null
$script:officeTags = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$script:canaryWrites = [Collections.Generic.List[string]]::new()

function Invoke-RestMethod
{
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'The fixture intercepts the live Azure REST write.')]
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string] $Uri, [string] $Method, [hashtable] $Headers, [int] $MaximumRedirection, [string] $Body, [string] $ContentType, [int] $TimeoutSec)

    if ($Uri -cne 'https://dev.azure.com/office/e853b87d-318c-4879-bedc-5855f3483b54/_apis/build/builds/918/tags?api-version=7.1' -or
        $Headers.Authorization -cne 'Bearer fixture-token' -or $MaximumRedirection -ne 0 -or $TimeoutSec -ne 30)
    {
        throw 'Office tag requests must target the current run with a bounded timeout.'
    }

    if ($Method -ceq 'Get')
    {
        return @{ value = @($script:officeTags) }
    }

    if ($Method -cne 'Post' -or $ContentType -cne 'application/json')
    {
        throw 'Office tag writes must use the JSON batch endpoint.'
    }

    $tags = @(ConvertFrom-Json -InputObject $Body)
    if ('github-actions-work-record-canary' -cin $tags)
    {
        if ($tags.Count -ne 2 -or 'github-actions-work-record' -cin $tags)
        {
            throw 'Commissioning tags must not appear in production discovery.'
        }

        $sample = $tags | Where-Object -FilterScript { $_ -cne 'github-actions-work-record-canary' }
        $script:canaryWrites.Add($sample)
        $script:officeTags.UnionWith([string[]] $tags)
        return @{ value = @($script:officeTags) }
    }

    if ($tags.Count -ne 2 -or 'github-actions-work-record' -cnotin $tags)
    {
        throw 'Discovery would miss the recorded outcome without the history filter tag.'
    }

    $script:recordedTag = $tags | Where-Object -FilterScript { $_ -cne 'github-actions-work-record' }
    return @{ value = $tags }
}

try
{
    $env:SYSTEM_ACCESSTOKEN = 'fixture-token'
    $env:SYSTEM_DEFINITIONID = '512'
    $tags = @(Get-OfficeProcessedGitHubRun -After $after)
    if ($tags.Count -ne 2 -or 'pr-automation-100-1' -cnotin $tags -or 'ci-pins-123-2' -cnotin $tags)
    {
        throw 'Discovery must keep processed attempt tags across successive Office history pages.'
    }

    $tags = @(Get-OfficeProcessedGitHubRun -After $after -IncludeRetries)
    if ($tags.Count -ne 3 -or 'retry-pr-automation-100-2' -cnotin $tags)
    {
        throw 'Retry discovery must preserve the separate Office retry marker.'
    }

    $env:BUILD_BUILDID = '918'
    $env:BUILD_SOURCEBRANCH = 'refs/heads/main'
    $env:BUILD_REPOSITORY_NAME = 'microsoft/PR-Metrics'
    Add-OfficeProcessedGitHubRun -Operation 'pr-automation' -RunId 100 -RunAttempt 2
    if ($script:recordedTag -cne 'pr-automation-100-2')
    {
        throw 'Successful handling must record the exact GitHub run attempt for future discovery.'
    }

    Add-OfficeProcessedGitHubRun -Operation 'pr-automation' -RunId 100 -RunAttempt 2 -Retry
    if ($script:recordedTag -cne 'retry-pr-automation-100-2')
    {
        throw 'Unfinished PR work must not be recorded as processed.'
    }

    Invoke-OfficeWorkRecordCanary
    if (($script:canaryWrites -join ',') -cne 'github-actions-attempt-canary-1,github-actions-attempt-canary-2,github-actions-attempt-canary-1' -or
        $script:officeTags.Count -ne 3)
    {
        throw 'Commissioning must verify two separate work records and an idempotent retry.'
    }
}
finally
{
    $env:SYSTEM_ACCESSTOKEN = $priorToken
    $env:SYSTEM_DEFINITIONID = $priorDefinition
    $env:BUILD_BUILDID = $priorBuild
    $env:BUILD_SOURCEBRANCH = $priorBranch
    $env:BUILD_REPOSITORY_NAME = $priorRepository
}

Write-Output -InputObject 'GitHub completed run discovery tests passed.'
