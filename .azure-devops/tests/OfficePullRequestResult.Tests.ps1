# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', '.github', 'workflow-scripts', 'OfficePullRequestResult.ps1')

$script:verifiedSha = 'a' * 40
$eventPayload = @{
    action = 'pr-metrics-office-pr-result'
    repository = @{ id = 309438703L }
    sender = @{ id = 288118622L; type = 'Bot' }
    client_payload = @{
        sourceRunId = 102L; sourceRunAttempt = 2L; sourceSha = $script:verifiedSha; officeBuildId = 456L
        commitState = 'success'; approvalState = 'failure'
    }
}
$writes = [Collections.Generic.List[object]]::new()
$script:currentStatuses = @()

function Get-AutomationSource
{
    param([long] $RunId, [int] $RunAttempt)

    return [pscustomobject]@{
        Valid = $RunId -eq 102 -and $RunAttempt -eq 2
        Repository = [pscustomobject]@{ id = 309438703L }
        Run = [pscustomobject]@{ head_sha = $script:verifiedSha }
    }
}

function Invoke-GitHubApi
{
    param([string] $Path, [string] $Method = 'GET', [hashtable] $Body)

    switch -CaseSensitive ($Path)
    {
        'repos/microsoft/PR-Metrics/actions/runs/102' { return [pscustomobject]@{ id = 102L; run_attempt = 2L } }
        "repos/microsoft/PR-Metrics/commits/$script:verifiedSha/status" { return [pscustomobject]@{ statuses = $script:currentStatuses } }
        "repos/microsoft/PR-Metrics/statuses/$script:verifiedSha"
        {
            if ($Method -cne 'POST') { throw 'Expected to write the status on the Build source SHA.' }
            $writes.Add($Body)
        }
        default { throw "Unexpected GitHub API path: $Path." }
    }
}

$priorRepository = $env:GITHUB_REPOSITORY
$priorRef = $env:GITHUB_REF
try
{
    $env:GITHUB_REPOSITORY = 'microsoft/PR-Metrics'
    $env:GITHUB_REF = 'refs/heads/main'
    Publish-OfficePullRequestResult -EventPayload $eventPayload
    if ($writes.Count -ne 2 -or $writes[0].context -cne 'Commit Changes' -or
        $writes[1].context -cne ('Dependabot ' + [char] 0x2013 + ' Automation') -or
        $writes[0].state -cne 'success' -or $writes[1].state -cne 'failure' -or
        $writes[1].target_url -cne 'https://dev.azure.com/office/OC/_build/results?buildId=456')
    {
        throw 'Expected both Office results on the verified SHA, with the fixed Office run link.'
    }

    $script:currentStatuses = @(foreach ($status in $writes) { $status + @{ creator = @{ id = 41898282L } } })
    $eventPayload.client_payload.commitState = 'pending'
    $eventPayload.client_payload.approvalState = 'pending'
    Publish-OfficePullRequestResult -EventPayload $eventPayload
    if ($writes.Count -ne 2)
    {
        throw 'A late pending message must not replace the completed result.'
    }

    $eventPayload.sender.id = 1L
    try
    {
        Publish-OfficePullRequestResult -EventPayload $eventPayload
        throw 'An unauthorized result was accepted.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The Office result does not come from the authorized GitHub App on main.')
        {
            throw
        }
    }

    $eventPayload.sender.id = 288118622L
    $eventPayload.client_payload.sourceSha = 'b' * 40
    try
    {
        Publish-OfficePullRequestResult -EventPayload $eventPayload
        throw 'A result for a different source SHA was accepted.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The Office result does not match the completed same-repository Build source.')
        {
            throw
        }
    }
}
finally
{
    $env:GITHUB_REPOSITORY = $priorRepository
    $env:GITHUB_REF = $priorRef
}

Write-Output -InputObject 'Office pull request result tests passed.'
