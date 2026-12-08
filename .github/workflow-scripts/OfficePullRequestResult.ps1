# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath 'PullRequestAutomation.ps1') -Mode Library

function Publish-OfficePullRequestResult
{
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'The fixed GitHub workflow publishes validated status results.')]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [System.Collections.IDictionary] $EventPayload)

    $ErrorActionPreference = 'Stop'
    if ($env:GITHUB_REPOSITORY -cne 'microsoft/PR-Metrics' -or $env:GITHUB_REF -cne 'refs/heads/main' -or
        $EventPayload['action'] -cne 'pr-metrics-office-pr-result' -or
        $EventPayload['repository'] -isnot [System.Collections.IDictionary] -or $EventPayload['repository']['id'] -ne 309438703L -or
        $EventPayload['sender'] -isnot [System.Collections.IDictionary] -or
        $EventPayload['sender']['id'] -ne 288118622L -or $EventPayload['sender']['type'] -cne 'Bot')
    {
        throw 'The Office result does not come from the authorized GitHub App on main.'
    }

    $data = $EventPayload['client_payload']
    $states = @('pending', 'success', 'failure', 'error')
    if ($data -isnot [System.Collections.IDictionary] -or $data.Count -ne 6 -or
        $data['sourceRunId'] -isnot [long] -or $data['sourceRunId'] -le 0 -or
        $data['sourceRunAttempt'] -isnot [long] -or $data['sourceRunAttempt'] -le 0 -or $data['sourceRunAttempt'] -gt [int]::MaxValue -or
        $data['officeBuildId'] -isnot [long] -or $data['officeBuildId'] -le 0 -or $data['officeBuildId'] -gt [int]::MaxValue -or
        $data['sourceSha'] -isnot [string] -or -not (Test-AutomationSha -Value $data['sourceSha']) -or
        $data['commitState'] -isnot [string] -or $data['commitState'] -cnotin $states -or
        $data['approvalState'] -isnot [string] -or $data['approvalState'] -cnotin $states -or
        (($data['commitState'] -ceq 'pending') -ne ($data['approvalState'] -ceq 'pending')))
    {
        throw 'The Office result does not have the expected Build and status fields.'
    }

    $id = $data['sourceRunId']
    $attempt = $data['sourceRunAttempt']
    $sha = $data['sourceSha']
    $officeBuild = $data['officeBuildId']
    $source = Get-AutomationSource -RunId $id -RunAttempt $attempt
    if (-not $source.Valid -or $source.Repository.id -ne 309438703L -or $source.Run.head_sha -cne $sha)
    {
        throw 'The Office result does not match the completed same-repository Build source.'
    }

    $base = 'repos/microsoft/PR-Metrics'
    $latest = Invoke-GitHubApi -Path "$base/actions/runs/$id"
    if ($latest.id -ne $id -or $latest.run_attempt -ne $attempt)
    {
        Write-Output -InputObject "Ignored Office result for superseded Build run $id, attempt $attempt."
        return
    }

    $statuses = (Invoke-GitHubApi -Path "$base/commits/$sha/status").statuses
    $officeUrl = 'https://dev.azure.com/office/OC/_build/results?buildId='
    $officeUrlPattern = '\A' + [regex]::Escape($officeUrl) + '([1-9][0-9]{0,9})\z'
    $results = @(
        @{ Name = 'Commit Changes'; State = $data['commitState']; Description = @{
                pending = 'Validating generated changes.'
                success = 'Validated generated changes.'
                failure = 'Patch production or generated commit failed.'
                error = 'Trusted generated changes did not complete.'
            } },
        @{ Name = $script:dependabotStatusName; State = $data['approvalState']; Description = @{
                pending = 'Verifying complete commit origin.'
                success = 'Approval policy evaluated; human review requirements remain.'
                failure = 'Trusted approval failed.'
                error = 'Trusted approval did not complete.'
            } }
    )
    foreach ($result in $results)
    {
        $prior = $statuses | Where-Object { $_.context -ceq $result.Name -and $_.creator.id -eq 41898282L } | Select-Object -First 1
        if ($null -ne $prior -and $prior.target_url -cmatch $officeUrlPattern)
        {
            $priorBuild = [long] $Matches[1]
            if ($priorBuild -gt $officeBuild -or ($priorBuild -eq $officeBuild -and
                    ($prior.state -ceq $result.State -or ($prior.state -cne 'pending' -and $result.State -ceq 'pending'))))
            {
                continue
            }
        }

        $null = Invoke-GitHubApi -Path "$base/statuses/$sha" -Method 'POST' -Body @{
            context = $result.Name
            state = $result.State
            description = $result.Description[$result.State]
            target_url = "$officeUrl$officeBuild"
        }
    }
}
