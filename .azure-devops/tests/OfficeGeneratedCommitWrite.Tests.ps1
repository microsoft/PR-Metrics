# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', '.github', 'workflow-scripts', 'PullRequestAutomation.ps1') -Mode Library

$env:GITHUB_REPOSITORY = 'microsoft/PR-Metrics'
$directory = [IO.Directory]::CreateTempSubdirectory('pr-metrics-office-generate-fixture-')
$env:RUNNER_TEMP = $directory.FullName
$script:parent = 'a' * 40
$script:sha = 'b' * 40
$script:tree = 'c' * 40
$script:message = ''
$script:mutationCount = 0
$job = '39ac7782-8856-4b79-bc1d-72219717b33f'

function Assert-AutomationHead
{
    param([object] $Context)

    return $Context.PullRequest
}

function Get-PullRequestApprovalEligibility
{
    param([object] $Context)

    return [pscustomobject]@{ Eligible = $true }
}

function Invoke-AutomationProcess
{
    param([string] $File, [string[]] $Arguments, [string] $Directory)

    if ($File -cne 'git' -or ($Arguments[0] -cne 'init' -and $script:parent -cnotin $Arguments))
    {
        throw 'Expected to prepare only the source commit as Git data.'
    }
}

function Get-GeneratedFileChange
{
    param([string] $RepositoryDirectory, [string] $SourceSha, [string] $PatchPath)

    return @{
        Paths = @('dist/index.mjs')
        Additions = @(@{ path = 'dist/index.mjs'; contents = 'QQ==' })
        Deletions = @()
        TreeSha = $script:tree
    }
}

function Invoke-AutomationWriteApi
{
    param([string] $Path, [string] $Method, [object] $Body)

    if ($Path -cne 'graphql' -or $Method -cne 'POST' -or $Body.variables.input.expectedHeadOid -cne $script:parent)
    {
        throw 'The generated commit must use the exact expected head.'
    }

    $script:mutationCount++
    $script:message = $Body.variables.input.message.body
    return [pscustomobject]@{ data = [pscustomobject]@{ createCommitOnBranch = [pscustomobject]@{
                commit = [pscustomobject]@{ oid = $script:sha }
            } } }
}

function Invoke-GitHubApi
{
    param([string] $Path)

    switch -CaseSensitive ($Path)
    {
        'users/microsoft-pr-metrics%5Bbot%5D' { return [pscustomobject]@{ id = 288118622L } }
        "repos/microsoft/PR-Metrics/commits/$script:sha"
        {
            return [pscustomobject]@{
                author = [pscustomobject]@{ id = 288118622L }
                parents = @([pscustomobject]@{ sha = $script:parent })
                commit = [pscustomobject]@{
                    verification = [pscustomobject]@{ verified = $true; reason = 'valid' }
                    tree = [pscustomobject]@{ sha = $script:tree }
                    message = "chore: fix linting, update dist folder`n`n$script:message"
                }
            }
        }
        default { throw "Unexpected GitHub request '$Path'." }
    }
}

try
{
    $patch = Join-Path -Path $directory.FullName -ChildPath 'patch'
    [IO.File]::WriteAllText($patch, 'fixture')
    $context = [pscustomobject]@{
        PatchReady = $true
        PullRequest = [pscustomobject]@{ number = 123L }
        Repository = [pscustomobject]@{ id = 309438703L }
        Run = [pscustomobject]@{ id = 150L; run_attempt = 2; head_sha = $script:parent; head_branch = 'dependabot/dependency' }
    }
    try
    {
        $null = New-PullRequestGeneratedCommit -Context $context -PatchPath $patch -OfficeProducer @{
            BuildId = 2147483648L; JobId = $job; Attempt = 2
        }
        throw 'An Office build ID outside the supported range was accepted.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'Generated commits require an authenticated Office build and job attempt.' -or $script:mutationCount -ne 0)
        {
            throw
        }
    }

    $producer = @{
        BuildId = 91; JobId = $job; Attempt = 2
    }
    try
    {
        $null = New-PullRequestGeneratedCommit -Context $context -PatchPath $patch -OfficeProducer $producer -ExpectedTreeSha ('d' * 40)
        throw 'A generated tree which differs from the verified intent was written.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The verified intent does not match the generated change tree.' -or $script:mutationCount -ne 0)
        {
            throw
        }
    }

    $result = New-PullRequestGeneratedCommit -Context $context -PatchPath $patch -OfficeProducer $producer -ExpectedTreeSha $script:tree
    $record = Get-Content -LiteralPath $result.ProvenancePath -Raw | ConvertFrom-Json -AsHashtable
    if ($script:mutationCount -ne 1 -or $script:message -cne 'PR-Metrics-Office-Build: 91' -or
        $result.GeneratedSha -cne $script:sha -or $record['schemaVersion'] -ne 2 -or $record['officeBuildId'] -ne 91 -or
        $record['officeJobId'] -cne $job -or $record['officeJobAttempt'] -ne 2 -or $record['pullRequestNumber'] -ne 123 -or
        $record['sourceRunId'] -ne 150 -or $record['sourceRunAttempt'] -ne 2 -or $record['parentSha'] -cne $script:parent -or
        $record['generatedSha'] -cne $script:sha -or -not $record['dependabotEligible'])
    {
        throw 'An Office-generated commit must bind the exact build, job, PR, source attempt, and generated SHA.'
    }
}
finally
{
    $directory.Delete($true)
}

Write-Output -InputObject 'Office generated commit writer tests passed.'
