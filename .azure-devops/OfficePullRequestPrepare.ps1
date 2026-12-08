# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'workflow-scripts', 'PullRequestAutomation.ps1') -Mode Library
. (Join-Path -Path $PSScriptRoot -ChildPath 'OfficeGeneratedCommitProvenance.ps1')

function Get-OfficePullRequestWork
{
    param
    (
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $RunAttempt
    )

    if ($env:GITHUB_REPOSITORY -cne 'microsoft/PR-Metrics')
    {
        throw 'Office PR preparation requires the fixed GitHub repository.'
    }

    $latest = Invoke-GitHubApi -Path "repos/microsoft/PR-Metrics/actions/runs/$RunId"
    if ($latest.id -ne $RunId -or $latest.run_attempt -ne $RunAttempt -or $latest.status -cne 'completed')
    {
        Write-Information -MessageData "Ignored superseded or incomplete Build run $RunId, attempt $RunAttempt." -InformationAction Continue
        return [pscustomobject]@{ Applicable = $false; PatchReady = $false; HasChanges = $false }
    }

    $context = Get-PullRequestAutomationContext -RunId $RunId -RunAttempt $RunAttempt `
        -OfficeRecoveryReader ${function:Get-OfficeRecoveredGeneratedCommit}
    if (-not $context.Applicable)
    {
        Write-Information -MessageData $context.Reason -InformationAction Continue
        return [pscustomobject]@{ Applicable = $false; PatchReady = $false; HasChanges = $false }
    }

    $patch = if ($context.PatchReady -and -not $context.RecoveredSha) { Get-PullRequestGeneratedPatch -Context $context }
    return [pscustomobject]@{
        Applicable = $true; PatchReady = $context.PatchReady; HasChanges = $null -ne $patch -and $patch.Length -gt 0
        PatchBytes = $patch; Context = $context; RecoveredSha = $context.RecoveredSha
    }
}

function Write-OfficeGeneratedIntent
{
    param
    (
        [Parameter(Mandatory)] [object] $Work,
        [Parameter(Mandatory)] [string] $Destination,
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $BuildId,
        [Parameter(Mandatory)] [guid] $JobId,
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $JobAttempt
    )

    if ($JobId -eq [guid]::Empty -or $env:GITHUB_REPOSITORY -cne 'microsoft/PR-Metrics')
    {
        throw 'Pre-write intent requires a valid Office job and the fixed repository.'
    }

    $treeSha = ''
    $record = @{ schemaVersion = 3; disposition = 'NoGeneratedChange' }
    if ($Work.HasChanges)
    {
        $context = $Work.Context
        $patch = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllBytes($patch, $Work.PatchBytes)
            $changes = Get-PullRequestGeneratedChangeSet -SourceSha $context.Run.head_sha -PatchPath $patch
        }
        finally
        {
            [IO.File]::Delete($patch)
        }

        if ($changes.Paths.Count -ne 0)
        {
            $eligibility = Get-PullRequestApprovalEligibility -Context $context -OfficeProvenanceReader ${function:Get-OfficeGeneratedCommitProvenance}
            $treeSha = $changes.TreeSha
            $record = @{
                schemaVersion = 3; repositoryId = $context.Repository.id; pullRequestNumber = $context.PullRequest.number
                parentSha = $context.Run.head_sha; treeSha = $treeSha
                sourceRunId = $context.Run.id; sourceRunAttempt = $context.Run.run_attempt
                officeBuildId = $BuildId; officeJobId = $JobId.ToString('D'); officeJobAttempt = $JobAttempt
                dependabotEligible = $eligibility.Eligible -and (Test-GeneratedApprovalPath -Paths $changes.Paths)
            }
        }
    }

    $record | ConvertTo-Json -Compress | Set-Content -LiteralPath $Destination -Encoding utf8NoBOM
    return $treeSha
}
