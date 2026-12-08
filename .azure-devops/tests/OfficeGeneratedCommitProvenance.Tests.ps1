# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', '.github', 'workflow-scripts', 'PullRequestAutomation.ps1') -Mode Library
. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'OfficeGeneratedCommitProvenance.ps1')

$parent = 'a' * 40
$generated = 'b' * 40
$jobId = '95d3384e-9dc4-48b3-aec8-24ba4288427e'
$displayedJob = @{
    id = $jobId; type = 'Job'; identifier = 'ProcessPullRequests.GenerateChanges.__default'
    state = 'completed'; result = 'succeeded'; attempt = 1
}
$evidence = @{
    DefinitionId = 512
    BuildId = 918
    PullRequestNumber = 123
    ParentSha = $parent
    GeneratedSha = $generated
    Build = @{
        id = 918; definition = @{ id = 512 }
        sourceBranch = 'refs/heads/main'; sourceVersion = 'c' * 40
        repository = @{ id = 'microsoft/PR-Metrics'; type = 'GitHub' }
    }
    Timeline = @(@{ id = '44e74121-cedc-4a5b-aafe-e22f551e58a8'; type = 'Stage'; result = 'succeeded' }, $displayedJob)
    Artifact = @{
        name = "pr-metrics-generated-$generated"; source = $jobId
        resource = @{ type = 'PipelineArtifact' }
    }
    Record = @{
        schemaVersion = 2; repositoryId = 309438703L; pullRequestNumber = 123
        generatedSha = $generated; parentSha = $parent
        sourceRunId = 100L; sourceRunAttempt = 2
        officeBuildId = 918; officeJobId = $jobId; officeJobAttempt = 1
        dependabotEligible = $true
    }
}

if (-not (Test-OfficeGeneratedCommitProvenance @evidence))
{
    throw 'Expected an exact generated commit record from the successful protected Office job.'
}

$evidence.Artifact.source = $evidence.Timeline[0].id
if (Test-OfficeGeneratedCommitProvenance @evidence)
{
    throw 'A generated commit record from another producer was trusted.'
}

$evidence.Artifact.source = $jobId
$displayedJob.result = 'failed'
if (Test-OfficeGeneratedCommitProvenance @evidence)
{
    throw 'A generated commit record from a failed job was trusted.'
}

$displayedJob.result = 'succeeded'
$evidence.Record.parentSha = 'd' * 40
if (Test-OfficeGeneratedCommitProvenance @evidence)
{
    throw 'A generated commit record for a different parent was trusted.'
}

$evidence.Record.parentSha = $parent
$env:SYSTEM_DEFINITIONID = '512'
$script:officeReads = 0
function Invoke-OfficeProvenanceApi
{
    param([string] $Path)

    $script:officeReads++
    switch -CaseSensitive ($Path)
    {
        'build/builds/918?api-version=7.1' { return $evidence.Build }
        'build/builds/918/timeline?api-version=7.1' { return @{ records = $evidence.Timeline } }
        'build/builds/918/artifacts?api-version=7.1' { return @{ value = @($evidence.Artifact) } }
        "pipelines/512/runs/918/artifacts?artifactName=$($evidence.Artifact.name)&`$expand=signedContent&api-version=7.1"
        {
            return @{ name = $evidence.Artifact.name; signedContent = @{ url = 'https://vsblob.dev.azure.com/example' } }
        }
        default { throw "Unexpected Office read '$Path'." }
    }
}

function Read-OfficeProvenanceRecord
{
    param([uri] $Uri, [string] $ArtifactName)

    if ($Uri.AbsoluteUri -cne 'https://vsblob.dev.azure.com/example' -or $ArtifactName -cne $evidence.Artifact.name)
    {
        throw 'Expected to read only the signed content returned by Office.'
    }

    return $evidence.Record
}

function Get-AutomationSource
{
    param([long] $RunId, [int] $RunAttempt)

    if ($RunId -ne 100 -or $RunAttempt -ne 2)
    {
        throw 'Provenance must independently verify its recorded Build attempt.'
    }

    return @{
        Valid = $true
        Repository = @{ id = 309438703L }
        Run = @{ head_sha = $parent; head_branch = 'dependabot/dependency' }
    }
}

$context = @{
    Repository = @{ id = 309438703L }
    PullRequest = @{ number = 123L; head = @{ sha = $generated } }
    Run = @{ id = 100L; run_attempt = 2; head_sha = $parent; head_branch = 'dependabot/dependency' }
}
$commit = @{ sha = $generated; parents = @(@{ sha = $parent }) }
$commit.author = @{ id = 288118622L; type = 'Bot' }
$commit.commit = @{
    message = "chore: fix linting, update dist folder`n`nPR-Metrics-Office-Build: 918"
    verification = @{ verified = $true; reason = 'valid' }
}
$proof = Get-GeneratedCommitProvenance -Context $context -Commit $commit -OfficeProvenanceReader ${function:Get-OfficeGeneratedCommitProvenance}
if (-not $proof.Eligible -or $proof.Record['sourceRunId'] -ne 100L -or $script:officeReads -ne 4)
{
    throw 'Expected proven Office commit identity, artifact source, and GitHub Build source.'
}

function Invoke-GitHubApi
{
    param([string] $Path)

    if ($Path -cne "repos/microsoft/PR-Metrics/commits/$generated")
    {
        throw 'Recovery must inspect only the exact current candidate head.'
    }

    return $commit
}

$evidence.Record.dependabotEligible = $false
if ((Get-OfficeRecoveredGeneratedCommit -Context $context) -cne $generated)
{
    throw 'Recovery must recognize an independently proven Office commit without granting Dependabot eligibility.'
}

$evidence.Record.dependabotEligible = $true
$context.Run.run_attempt = 3
if (Get-OfficeRecoveredGeneratedCommit -Context $context)
{
    throw 'A generated commit from a different Build attempt must not reconcile this attempt.'
}

$context.Run.run_attempt = 2
$originalResult = $displayedJob.result
$displayedJob.result = 'failed'
try
{
    $null = Get-OfficeRecoveredGeneratedCommit -Context $context
    throw 'An Office commit without a successful provenance job was silently treated as unrelated.'
}
catch
{
    if ($_.Exception.Message -cne 'The signed Office commit has no completed verified provenance.')
    {
        throw
    }
}

$displayedJob.result = $originalResult
$intentJobId = '95d3384e-9dc4-48b3-aace-24ba4288427e'
$tree = 'd' * 40
$commit.commit.tree = @{ sha = $tree }
$evidence.Timeline += @{
    id = $intentJobId; type = 'Job'; identifier = 'ProcessPullRequests.PrepareChanges.__default'
    state = 'completed'; result = 'succeeded'; attempt = 1
}
$evidence.Artifact = @{ name = 'pr-metrics-generated-intent'; source = $intentJobId; resource = @{ type = 'PipelineArtifact' } }
$evidence.Record.treeSha = $tree
$evidence.Record.schemaVersion = 3
$evidence.Record.officeJobId = $intentJobId
$evidence.Record.Remove('generatedSha')
$displayedJob.result = 'failed'
$proof = Get-GeneratedCommitProvenance -Context $context -Commit $commit -OfficeProvenanceReader ${function:Get-OfficeGeneratedCommitProvenance}
if (-not $proof.Eligible -or $proof.Record['generatedSha'] -cne $generated -or
    (Get-OfficeRecoveredGeneratedCommit -Context $context) -cne $generated)
{
    throw 'The verified pre-write intent and exact signed commit tree must reconcile an interrupted provenance upload.'
}

$evidence.Record.dependabotEligible = $false
$proof = Get-GeneratedCommitProvenance -Context $context -Commit $commit -OfficeProvenanceReader ${function:Get-OfficeGeneratedCommitProvenance}
if ($proof.Eligible -or (Get-OfficeRecoveredGeneratedCommit -Context $context) -cne $generated)
{
    throw 'Recovery must not turn a verified but ineligible intent into approval evidence.'
}

$evidence.Record.dependabotEligible = $true
$commit.commit.tree.sha = 'e' * 40
$proof = Get-GeneratedCommitProvenance -Context $context -Commit $commit -OfficeProvenanceReader ${function:Get-OfficeGeneratedCommitProvenance}
if ($proof.Eligible)
{
    throw 'An App-signed commit with a different tree must not qualify as the intended generated change.'
}

$evidence.Build.definition.id = 511
$script:officeReads = 0
$proof = Get-GeneratedCommitProvenance -Context $context -Commit $commit -OfficeProvenanceReader ${function:Get-OfficeGeneratedCommitProvenance}
if ($proof.Eligible -or $script:officeReads -ne 1)
{
    throw 'A different Office pipeline must not supply a generated commit record.'
}

$commit.commit.message += "`nPR-Metrics-Automation-Run: 42"
$script:officeReads = 0
$proof = Get-GeneratedCommitProvenance -Context $context -Commit $commit -OfficeProvenanceReader ${function:Get-OfficeGeneratedCommitProvenance}
if ($proof.Eligible -or $script:officeReads -ne 0)
{
    throw 'An ambiguous Office and GitHub run reference must not select a provenance reader.'
}

$evidence.Artifact = @{ name = 'office-provenance-canary'; source = $intentJobId; resource = @{ type = 'PipelineArtifact' } }
$evidence.Record = @{ schemaVersion = 1; officeBuildId = 918; officeJobId = $intentJobId }
$evidence.Timeline[-1].identifier = 'Commissioning.PublishOfficeProofCanary.__default'
Invoke-OfficeProvenanceCanary -BuildId 918 -DefinitionId 512
$evidence.Artifact.source = $jobId
try
{
    Invoke-OfficeProvenanceCanary -BuildId 918 -DefinitionId 512
    throw 'The canary did not detect a native artifact from an unexpected source.'
}
catch
{
    if ($_.Exception.Message -cne 'The native Office canary artifact did not bind to its successful producing job.')
    {
        throw
    }
}

Write-Output -InputObject 'Office generated commit provenance tests passed.'
