# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

function Test-GitHubCiPinReleasePullRequest
{
    param([System.Collections.IDictionary] $PullRequest, [long] $Number)

    return $PullRequest['number'] -eq $Number -and $PullRequest['state'] -ceq 'open' -and
        $PullRequest['user']['id'] -eq 288118622L -and $PullRequest['base']['repo']['id'] -eq 309438703L -and
        $PullRequest['head']['repo']['id'] -eq 309438703L -and $PullRequest['base']['ref'] -ceq 'main' -and
        $PullRequest['head']['ref'] -cmatch '\Arelease/v[0-9]+\.[0-9]+\.[0-9]+\z' -and
        $PullRequest['head']['sha'] -cmatch '\A[0-9a-f]{40}\z' -and
        'release' -cin @($PullRequest['labels'] | ForEach-Object { $_['name'] })
}

function Get-GitHubCiPinRequest
{
    param([Parameter(Mandatory)] [System.Collections.IDictionary] $EventPayload)

    $payload = $EventPayload['client_payload']
    if ($EventPayload['action'] -cne 'pr-metrics-release-pr-ready' -or
        $EventPayload['repository'] -isnot [System.Collections.IDictionary] -or $EventPayload['repository']['id'] -ne 309438703L -or
        $EventPayload['sender'] -isnot [System.Collections.IDictionary] -or $EventPayload['sender']['id'] -ne 288118622L -or
        $EventPayload['sender']['type'] -cne 'Bot' -or $payload -isnot [System.Collections.IDictionary] -or
        $payload['pullRequestNumber'] -isnot [long] -or $payload['pullRequestNumber'] -le 0 -or
        $payload['expectedHeadSha'] -isnot [string] -or $payload['expectedHeadSha'] -cnotmatch '\A[0-9a-f]{40}\z')
    {
        throw 'The CI pin request does not match the authorised release event.'
    }

    $refresh = 0L
    if ($payload.Contains('refreshNumber'))
    {
        $refresh = $payload['refreshNumber']
        if ($refresh -isnot [long] -or $refresh -ne 1L -or $payload['refreshOf'] -isnot [string] -or
            $payload['refreshOf'] -cnotmatch '\A[1-9][0-9]{0,18}-[1-9][0-9]{0,9}\z')
        {
            throw 'The release CI pin event has an invalid automatic refresh number.'
        }
    }
    elseif ($payload.Contains('refreshOf'))
    {
        throw 'The initial release CI pin event must not identify an automatic refresh.'
    }

    return @{ pullRequestNumber = $payload['pullRequestNumber']; expectedHeadSha = $payload['expectedHeadSha']; refreshNumber = $refresh }
}

function Get-GitHubCiPinProposal
{
    param
    (
        [System.Collections.IDictionary] $AgentOutput,
        [System.Collections.IDictionary] $PullRequest,
        [string] $EventName,
        [System.Collections.IDictionary] $EventPayload
    )

    $items = @($AgentOutput['items'])
    if (@($AgentOutput['errors']).Count -ne 0 -or $items.Count -ne 1 -or
        $items[0] -isnot [System.Collections.IDictionary] -or $items[0]['type'] -cne 'push_to_pull_request_branch' -or
        $items[0]['pull_request_number'] -isnot [long] -or $items[0]['pull_request_number'] -le 0 -or
        $items[0]['commit_message'] -cnotmatch '\Achore: refresh CI pins\r?\n\r?\nPR-Metrics-Pin-Base: ([0-9a-f]{40})\z')
    {
        throw 'Expected one CI pin proposal with an exact pull request number and base SHA.'
    }

    $sha = $Matches[1]
    $number = $items[0]['pull_request_number']
    $refresh = 0L
    if ($EventName -ceq 'repository_dispatch')
    {
        $request = Get-GitHubCiPinRequest -EventPayload $EventPayload
        if ($request.pullRequestNumber -ne $number -or $request.expectedHeadSha -cne $sha)
        {
            throw 'The CI pin proposal does not match the authorised release event.'
        }

        $refresh = $request.refreshNumber
    }
    elseif ($EventName -cne 'workflow_dispatch')
    {
        throw 'The CI pin proposal has an unexpected trigger.'
    }

    if (-not (Test-GitHubCiPinReleasePullRequest -PullRequest $PullRequest -Number $number) -or $PullRequest['head']['sha'] -cne $sha)
    {
        throw 'The CI pin proposal no longer matches an eligible release pull request.'
    }

    return @{ pullRequestNumber = $number; expectedHeadSha = $sha; refreshNumber = $refresh }
}

function Write-GitHubCiPinProposal
{
    param([string] $AgentDirectory, [string] $Destination)

    $ErrorActionPreference = 'Stop'
    if ($env:GITHUB_REF -cne 'refs/heads/main' -or $env:GITHUB_REPOSITORY_ID -ne '309438703' -or
        $env:DETECTION_CONCLUSION -cne 'success' -or $env:STAGED_RESULT -cne 'success')
    {
        throw 'A trusted, clean staged proposal is required for CI pin export.'
    }

    $outputPath = Join-Path -Path $AgentDirectory -ChildPath 'agent_output.json'
    $output = Get-Item -LiteralPath $outputPath
    $patches = @(Get-ChildItem -LiteralPath $AgentDirectory -File -Filter 'aw-*.patch')
    if ($output.Length -gt 64KB -or $patches.Count -ne 1 -or $patches[0].Length -le 0 -or $patches[0].Length -gt 4MB)
    {
        throw 'Expected bounded agent output and exactly one CI pin patch.'
    }

    $agentOutput = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
    $items = @($agentOutput['items'])
    if ($items.Count -ne 1 -or $items[0]['pull_request_number'] -isnot [long] -or $items[0]['pull_request_number'] -le 0)
    {
        throw 'The agent output has no valid CI pin pull request number.'
    }

    $eventPayload = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json -AsHashtable
    $number = $items[0]['pull_request_number']
    $json = & gh api --hostname github.com "repos/microsoft/PR-Metrics/pulls/$number"
    if ($LASTEXITCODE -ne 0)
    {
        throw "Unable to verify CI pin pull request #$number."
    }

    $pull = ($json -join "`n") | ConvertFrom-Json -AsHashtable
    $proposal = Get-GitHubCiPinProposal -AgentOutput $agentOutput -PullRequest $pull -EventName $env:GITHUB_EVENT_NAME -EventPayload $eventPayload
    [void] [IO.Directory]::CreateDirectory($Destination)
    $proposal | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path -Path $Destination -ChildPath 'proposal.json') -Encoding utf8NoBOM
    [IO.File]::Copy($patches[0].FullName, (Join-Path -Path $Destination -ChildPath 'ci-pins.patch'))
}
