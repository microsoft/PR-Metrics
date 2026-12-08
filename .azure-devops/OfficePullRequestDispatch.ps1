# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'workflow-scripts', 'PullRequestAutomation.ps1') -Mode Library

function Send-OfficePullRequestResult
{
    param
    (
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $RunAttempt,
        [Parameter(Mandatory)] [ValidateSet('pending', 'success', 'failure', 'error', IgnoreCase = $false)] [string] $CommitState,
        [Parameter(Mandatory)] [ValidateSet('pending', 'success', 'failure', 'error', IgnoreCase = $false)] [string] $ApprovalState
    )

    $ErrorActionPreference = 'Stop'
    $officeBuild = 0
    if ($env:SYSTEM_COLLECTIONURI -cnotin @('https://dev.azure.com/office/', 'https://office.visualstudio.com/') -or
        $env:SYSTEM_TEAMPROJECTID -ine 'e853b87d-318c-4879-bedc-5855f3483b54' -or
        $env:BUILD_REPOSITORY_NAME -cne 'microsoft/PR-Metrics' -or $env:BUILD_SOURCEBRANCH -cne 'refs/heads/main' -or
        -not [int]::TryParse($env:BUILD_BUILDID, [Globalization.NumberStyles]::None, [cultureinfo]::InvariantCulture, [ref] $officeBuild) -or
        $officeBuild -le 0 -or (($CommitState -ceq 'pending') -ne ($ApprovalState -ceq 'pending')))
    {
        throw 'Status reporting requires a protected Office run and consistent status states.'
    }

    $originalRepository = $env:GITHUB_REPOSITORY
    $env:GITHUB_REPOSITORY = 'microsoft/PR-Metrics'
    try
    {
        $source = Get-AutomationSource -RunId $RunId -RunAttempt $RunAttempt
        if (-not $source.Valid -or $source.Repository.id -ne 309438703L -or -not (Test-AutomationSha -Value $source.Run.head_sha))
        {
            Write-Output -InputObject "No authorized same-repository Build source for $RunId, attempt $RunAttempt."
            return
        }

        $base = 'repos/microsoft/PR-Metrics'
        $jobs = @(Get-AutomationPage -Path "$base/actions/runs/$RunId/attempts/$RunAttempt/jobs" -Property 'jobs')
        if (@($jobs | Where-Object -Property name -In -Value @('Commit Changes', $script:dependabotStatusName)).Count -ne 0)
        {
            Write-Output -InputObject "The legacy Build run $RunId owns its automation statuses."
            return
        }

        $null = Invoke-AutomationWriteApi -Path "$base/dispatches" -Method 'POST' -Body @{
            event_type = 'pr-metrics-office-pr-result'
            client_payload = @{
                sourceRunId = $RunId; sourceRunAttempt = $RunAttempt; sourceSha = $source.Run.head_sha
                officeBuildId = $officeBuild; commitState = $CommitState; approvalState = $ApprovalState
            }
        }
    }
    finally
    {
        $env:GITHUB_REPOSITORY = $originalRepository
    }
}
