# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', '.github', 'workflow-scripts', 'GitHubCiPinProposal.ps1')

$sha = 'a' * 40
$proposal = @{
    items = @(@{
        type = 'push_to_pull_request_branch'
        pull_request_number = 123L
        commit_message = "chore: refresh CI pins`n`nPR-Metrics-Pin-Base: $sha"
    })
    errors = @()
}
$pull = @{
    number = 123L; state = 'open'; user = @{ id = 288118622L }
    base = @{ ref = 'main'; repo = @{ id = 309438703L } }
    head = @{ ref = 'release/v1.8.5'; repo = @{ id = 309438703L }; sha = $sha }
    labels = @(@{ name = 'release' })
}
$dispatch = @{
    action = 'pr-metrics-release-pr-ready'
    repository = @{ id = 309438703L }
    sender = @{ id = 288118622L; type = 'Bot' }
    client_payload = @{ pullRequestNumber = 123L; expectedHeadSha = $sha }
}

$request = Get-GitHubCiPinRequest -EventPayload $dispatch
if ($request.pullRequestNumber -ne 123L -or $request.expectedHeadSha -cne $sha -or $request.refreshNumber -ne 0)
{
    throw 'The trusted event must identify the original request without agent output.'
}

$dispatch.client_payload.refreshNumber = 1L
$dispatch.client_payload.refreshOf = '150-2'
$request = Get-GitHubCiPinRequest -EventPayload $dispatch
if ($request.refreshNumber -ne 1L)
{
    throw 'The authenticated request must preserve the one automatic refresh.'
}

foreach ($invalid in @('1', 0L, 2L))
{
    $dispatch.client_payload.refreshNumber = $invalid
    try
    {
        $null = Get-GitHubCiPinRequest -EventPayload $dispatch
        throw 'An invalid refresh number was accepted.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The release CI pin event has an invalid automatic refresh number.')
        {
            throw
        }
    }
}

$dispatch.client_payload.Remove('refreshNumber')
$dispatch.client_payload.Remove('refreshOf')
$dispatch.sender.id = 41898282L
try
{
    $null = Get-GitHubCiPinRequest -EventPayload $dispatch
    throw 'The request accepted a different App.'
}
catch
{
    if ($_.Exception.Message -cne 'The CI pin request does not match the authorised release event.')
    {
        throw
    }
}

$dispatch.sender.id = 288118622L
$result = Get-GitHubCiPinProposal -AgentOutput $proposal -PullRequest $pull -EventName 'repository_dispatch' -EventPayload $dispatch
if ($result.pullRequestNumber -ne 123L -or $result.expectedHeadSha -cne $sha)
{
    throw 'Expected to bind a proposal to the exact App-initiated release PR and head.'
}

$pull.head.sha = 'b' * 40
try
{
    $null = Get-GitHubCiPinProposal -AgentOutput $proposal -PullRequest $pull -EventName 'repository_dispatch' -EventPayload $dispatch
    throw 'A proposal for an old head was accepted.'
}
catch
{
    if ($_.Exception.Message -cne 'The CI pin proposal no longer matches an eligible release pull request.')
    {
        throw
    }
}

Write-Output -InputObject 'GitHub CI pin proposal tests passed.'
