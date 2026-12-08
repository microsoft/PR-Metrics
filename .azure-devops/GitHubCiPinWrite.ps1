# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubReleaseWrite.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'workflow-scripts', 'GitHubCiPinProposal.ps1')

function Invoke-GitHubCiPinWrite
{
    param
    (
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $PullRequestNumber,
        [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{40}\z')] [string] $ExpectedHeadSha,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary[]] $Additions
    )

    $ErrorActionPreference = 'Stop'
    if ($ExpectedHeadSha -cnotmatch '\A[0-9a-f]{40}\z' -or $Additions.Count -gt 32)
    {
        throw 'A CI pin write requires an exact head and a bounded validated change set.'
    }

    $allowed = @(
        '.github/workflows/build.yml', '.github/workflows/pr-automation.yml', '.github/workflows/release-publish.yml',
        '.github/workflows/update-ci-dependencies.md', '.github/workflows/update-ci-dependencies.lock.yml',
        '.github/aw/actions-lock.json', '.github/actions/mint-github-app-token/action.yml', 'package.json',
        '.nvmrc', 'docs/dependency-management.md'
    )
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($addition in $Additions)
    {
        $path = $addition['path']
        $contents = $addition['contents']
        if ($addition.Count -ne 2 -or $path -isnot [string] -or
            ($path -cnotin $allowed -and $path -cnotmatch '\A\.azure-devops/[A-Za-z0-9_.-]+\.yml\z') -or
            -not $seen.Add($path) -or $contents -isnot [string] -or $contents.Length -le 0 -or $contents.Length -gt 6MB)
        {
            throw 'The verified CI pin changes contain an unexpected file or invalid data.'
        }

        $null = [Convert]::FromBase64String($contents)
    }

    $base = 'repos/microsoft/PR-Metrics'
    $pull = Invoke-GitHubReleaseWriteApi -Path "$base/pulls/$PullRequestNumber"
    if (-not (Test-GitHubCiPinReleasePullRequest -PullRequest $pull -Number $PullRequestNumber))
    {
        throw 'The CI pin target is not an eligible same-repository release pull request.'
    }

    $head = $pull['head']['sha']
    if ($Additions.Count -eq 0)
    {
        return [pscustomobject]@{ Disposition = $(if ($head -ceq $ExpectedHeadSha) { 'NoChange' } else { 'Stale' }); CommitSha = $head }
    }

    if ($pull['commits'] -le 0 -or $pull['commits'] -gt 250)
    {
        throw 'The release PR history exceeds the verifiable commit range.'
    }

    $pages = Invoke-GitHubReleaseWriteApi -Path "$base/pulls/$PullRequestNumber/commits?per_page=100" -Paginate
    $commits = @(foreach ($page in $pages) { $page })
    if ($commits.Count -ne $pull['commits'] -or $commits[-1]['sha'] -cne $head)
    {
        throw 'The release PR changed while verifying its pin commit history.'
    }

    $headline = 'chore: refresh CI pins'
    $body = "PR-Metrics-Pin-Base: $ExpectedHeadSha"
    $message = "$headline`n`n$body"
    $prior = @($commits | Where-Object {
            $_['author'] -is [System.Collections.IDictionary] -and $_['author']['id'] -eq 288118622L -and
            $_['commit']['verification']['verified'] -eq $true -and $_['commit']['verification']['reason'] -ceq 'valid' -and
            @($_['parents']).Count -eq 1 -and $_['parents'][0]['sha'] -cmatch '\A[0-9a-f]{40}\z' -and
            $_['commit']['message'] -ceq "$headline`n`nPR-Metrics-Pin-Base: $($_['parents'][0]['sha'])"
        })
    if ($prior.Count -gt 1)
    {
        throw 'The release PR has more than one signed CI pin commit.'
    }

    if ($prior.Count -eq 1)
    {
        $priorSha = $prior[0]['sha']
        if ($priorSha -cnotmatch '\A[0-9a-f]{40}\z')
        {
            throw 'The previous CI pin commit has no valid SHA.'
        }

        if ($prior[0]['commit']['message'] -cne $message)
        {
            return [pscustomobject]@{ Disposition = 'AlreadyPinned'; CommitSha = $priorSha }
        }

        $commit = Invoke-GitHubReleaseWriteApi -Path "$base/commits/$priorSha"
        if ($commit['sha'] -cne $priorSha -or -not (Test-GitHubAppBranchCommit `
                -Commit $commit -SourceSha $ExpectedHeadSha -Message $message -Additions $Additions))
        {
            throw 'The existing signed CI pin commit differs from the verified proposal.'
        }

        return [pscustomobject]@{ Disposition = 'AlreadyApplied'; CommitSha = $priorSha }
    }

    if ($head -cne $ExpectedHeadSha)
    {
        return [pscustomobject]@{ Disposition = 'Stale'; CommitSha = $head }
    }

    $latest = Invoke-GitHubReleaseWriteApi -Path "$base/pulls/$PullRequestNumber"
    if (-not (Test-GitHubCiPinReleasePullRequest -PullRequest $latest -Number $PullRequestNumber) -or
        $latest['head']['ref'] -cne $pull['head']['ref'])
    {
        throw 'The release PR stopped meeting the CI pin policy before the commit.'
    }

    if ($latest['head']['sha'] -cne $ExpectedHeadSha)
    {
        return [pscustomobject]@{ Disposition = 'Stale'; CommitSha = $latest['head']['sha'] }
    }

    $response = Invoke-GitHubReleaseWriteApi -Path 'graphql' -Body @{
        query = 'mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }'
        variables = @{
            input = @{
                branch = @{ repositoryNameWithOwner = 'microsoft/PR-Metrics'; branchName = $pull['head']['ref'] }
                expectedHeadOid = $ExpectedHeadSha
                message = @{ headline = $headline; body = $body }
                fileChanges = @{ additions = $Additions }
            }
        }
    }
    if ($null -eq $response -or $response['errors'] -or
        $response['data']['createCommitOnBranch']['commit']['oid'] -cnotmatch '\A[0-9a-f]{40}\z')
    {
        throw 'GitHub did not return a signed CI pin commit SHA.'
    }

    $sha = $response['data']['createCommitOnBranch']['commit']['oid']
    $commit = Invoke-GitHubReleaseWriteApi -Path "$base/commits/$sha"
    if ($commit['sha'] -cne $sha -or -not (Test-GitHubAppBranchCommit `
            -Commit $commit -SourceSha $ExpectedHeadSha -Message $message -Additions $Additions))
    {
        throw 'The new CI pin commit signature, parent, or exact files failed read-back verification.'
    }

    return [pscustomobject]@{ Disposition = 'Published'; CommitSha = $sha }
}
