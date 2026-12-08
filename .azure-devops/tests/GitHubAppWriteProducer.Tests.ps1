# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubAppWriteProducer.ps1')

$sha = '4b3f8521280a97e66ed665a5a259c0b430752e20'
$run = @{
    id = 100L; workflow_id = 20L; run_attempt = 2L; head_sha = $sha
    head_branch = 'main'; path = '.github/workflows/release-publish.yml'; event = 'push'
    status = 'completed'; conclusion = 'success'
    repository = @{ id = 309438703L }; head_repository = @{ id = 309438703L }
}
$job = @{
    id = 200L; run_id = 100L; run_attempt = 2L; name = 'Release'
    status = 'completed'; conclusion = 'success'
    started_at = [DateTimeOffset]::Parse('2026-12-04T10:00:00Z')
    completed_at = [DateTimeOffset]::Parse('2026-12-04T10:00:15Z')
}
$artifact = @{
    id = 300L; name = 'github-release-2'; expired = $false
    created_at = [DateTimeOffset]::Parse('2026-12-04T10:00:10Z')
    digest = 'sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
    workflow_run = @{ id = 100L; repository_id = 309438703L; head_repository_id = 309438703L; head_sha = $sha }
}

function Get-GitHubProducerApi
{
    param([string] $Path, [switch] $Paginate)

    switch -Wildcard ($Path)
    {
        '*/workflows/release-publish.yml' { return @{ id = 20L; path = '.github/workflows/release-publish.yml' } }
        '*/workflows/update-ci-dependencies.lock.yml' { return @{ id = 20L; path = '.github/workflows/update-ci-dependencies.lock.yml' } }
        '*/runs/100/attempts/2' { return $run }
        '*/runs/100/attempts/2/jobs?per_page=100'
        {
            if (-not $Paginate) { throw 'Expected to page all producer jobs.' }
            return @{ jobs = @($job) }
        }
        '*/runs/100/artifacts?per_page=100*'
        {
            if (-not $Paginate) { throw 'Expected to page all release artifacts.' }
            return @{ artifacts = @($artifact) }
        }
        default { throw "Unexpected GitHub read at '$Path'." }
    }
}

$originalCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
try
{
    [System.Threading.Thread]::CurrentThread.CurrentCulture = [cultureinfo]::GetCultureInfo('fr-FR')
    $result = Get-GitHubCompletedProducer -Operation 'github-release' -RunId 100 -RunAttempt 2
    if ($result.Artifact.id -ne 300L -or $result.SourceSha -cne $sha)
    {
        throw 'Expected the signed source and exact release artifact.'
    }
}
finally
{
    [System.Threading.Thread]::CurrentThread.CurrentCulture = $originalCulture
}

foreach ($case in @(
        @{ object = $run; field = 'status'; value = 'in_progress'; message = 'Expected a successful completed GitHub run for github-release.' },
        @{ object = $run; field = 'event'; value = 'pull_request'; message = 'Expected a successful completed GitHub run for github-release.' },
        @{ object = $job; field = 'run_attempt'; value = 1L; message = 'The producer job does not belong to this GitHub run attempt.' },
        @{ object = $artifact; field = 'created_at'; value = '2026-12-04T09:59:59Z'; message = 'The artifact does not belong to the successful producer job.' }
    ))
{
    $previous = $case.object[$case.field]
    try
    {
        $case.object[$case.field] = $case.value
        $null = Get-GitHubCompletedProducer -Operation 'github-release' -RunId 100 -RunAttempt 2
        throw 'An unauthenticated release producer was accepted.'
    }
    catch
    {
        if ($_.Exception.Message -cne $case.message)
        {
            throw
        }
    }
    finally
    {
        $case.object[$case.field] = $previous
    }
}

$run.path = '.github/workflows/update-ci-dependencies.lock.yml'
$run.event = 'repository_dispatch'
$job.name = 'Export CI Pin Proposal'
$artifact.name = 'ci-pin-proposal-2'
$result = Get-GitHubCompletedProducer -Operation 'ci-pins' -RunId 100 -RunAttempt 2
if ($result.Artifact.id -ne 300L)
{
    throw 'Expected to retrieve the proposal from the completed threat-gated export job.'
}

$job.conclusion = 'skipped'
if ($null -ne (Get-GitHubCompletedProducer -Operation 'ci-pins' -RunId 100 -RunAttempt 2))
{
    throw 'A completed pin workflow without an exported proposal must not become write work.'
}

$run.conclusion = 'failure'
$job.name = 'Record CI Pin Request'
$job.conclusion = 'success'
$artifact.name = 'ci-pin-request-2'
$result = Get-GitHubCompletedProducer -Operation 'ci-pins' -RunId 100 -RunAttempt 2 -PinRequest
if ($result.Artifact.id -ne 300L -or $result.Conclusion -cne 'failure')
{
    throw 'Only the successful independent receipt job may supply an authenticated request from a failed pin run.'
}

$run.conclusion = 'success'
$job.name = 'Export CI Pin Proposal'
$job.conclusion = 'skipped'
$run.head_branch = 'candidate'
try
{
    $null = Get-GitHubCompletedProducer -Operation 'ci-pins' -RunId 100 -RunAttempt 2
    throw 'A skipped export from a candidate branch was treated as a trusted no-op.'
}
catch
{
    if ($_.Exception.Message -cne 'The producer run does not belong to trusted main.')
    {
        throw
    }
}

Write-Output -InputObject 'GitHub producer evidence tests passed.'
