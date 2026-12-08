# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubCiPinWrite.ps1')

$script:initialSha = 'a' * 40
$script:writtenSha = 'b' * 40
$script:pinBytes = [Text.Encoding]::UTF8.GetBytes('verified pin')
$script:pinPath = '.github/workflows/build.yml'
$blobHeader = [Text.Encoding]::ASCII.GetBytes("blob $($script:pinBytes.Length)`0")
$blob = [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]] ($blobHeader + $script:pinBytes))).ToLowerInvariant()
$script:pinCommit = @{
    sha = $script:writtenSha
    author = @{ id = 288118622L }
    commit = @{
        message = "chore: refresh CI pins`n`nPR-Metrics-Pin-Base: $script:initialSha"
        verification = @{ verified = $true; reason = 'valid' }
    }
    parents = @(@{ sha = $script:initialSha })
    files = @(@{ filename = $script:pinPath; status = 'modified'; sha = $blob })
}
$script:targetPr = @{
    number = 123L; state = 'open'; user = @{ id = 288118622L }; commits = 1
    base = @{ ref = 'main'; repo = @{ id = 309438703L } }
    head = @{ ref = 'release/v1.8.5'; repo = @{ id = 309438703L }; sha = $script:initialSha }
    labels = @(@{ name = 'release' })
}
$script:pinHistory = @(@{ sha = $script:initialSha; commit = @{ message = 'feat: release v1.8.5' } })
$script:writeCount = 0

function Invoke-GitHubReleaseWriteApi
{
    param([string] $Path, [System.Collections.IDictionary] $Body, [switch] $Paginate)

    switch -CaseSensitive ($Path)
    {
        'repos/microsoft/PR-Metrics/pulls/123' { return $script:targetPr }
        'repos/microsoft/PR-Metrics/pulls/123/commits?per_page=100'
        {
            if (-not $Paginate) { throw 'Expected to obtain the complete release history.' }
            return , @($script:pinHistory)
        }
        "repos/microsoft/PR-Metrics/commits/$script:writtenSha" { return $script:pinCommit }
        'graphql'
        {
            $inputData = $Body.variables.input
            if ($inputData.expectedHeadOid -cne $script:initialSha -or
                $inputData.branch.branchName -cne 'release/v1.8.5' -or
                $inputData.fileChanges.additions.Count -ne 1 -or $inputData.fileChanges.additions[0].path -cne $script:pinPath -or
                $inputData.fileChanges.additions[0].contents -cne [Convert]::ToBase64String($script:pinBytes))
            {
                throw 'Expected one signed commit on the exact validated head and files.'
            }

            $script:writeCount++
            $script:targetPr.head.sha = $script:writtenSha
            $script:targetPr.commits++
            $script:pinHistory += $script:pinCommit
            return @{ data = @{ createCommitOnBranch = @{ commit = @{ oid = $script:writtenSha } } } }
        }
        default { throw "Unexpected GitHub write API path: $Path." }
    }
}

$arguments = @{
    PullRequestNumber = 123L
    ExpectedHeadSha = $script:initialSha
    Additions = @(@{ path = $script:pinPath; contents = [Convert]::ToBase64String($script:pinBytes) })
}
$result = Invoke-GitHubCiPinWrite @arguments
if ($result.Disposition -cne 'Published' -or $result.CommitSha -cne $script:writtenSha -or $script:writeCount -ne 1)
{
    throw 'The verified action pins were not published as one expected-head commit.'
}

$result = Invoke-GitHubCiPinWrite @arguments
if ($result.Disposition -cne 'AlreadyApplied' -or $result.CommitSha -cne $script:writtenSha -or $script:writeCount -ne 1)
{
    throw 'Retrying the same validated pin proposal must not publish twice.'
}

$script:targetPr.head.sha = 'c' * 40
$script:targetPr.commits = 1
$script:pinHistory = @(@{ sha = $script:targetPr.head.sha; commit = @{ message = 'Changed head' } })
$result = Invoke-GitHubCiPinWrite @arguments
if ($result.Disposition -cne 'Stale' -or $script:writeCount -ne 1)
{
    throw 'A moved head without the matching signed effect must not be changed.'
}

$script:targetPr.head.repo.id = 1L
try
{
    $null = Invoke-GitHubCiPinWrite @arguments
    throw 'A fork was considered an eligible release PR.'
}
catch
{
    if ($_.Exception.Message -cne 'The CI pin target is not an eligible same-repository release pull request.')
    {
        throw
    }
}

Write-Output -InputObject 'GitHub CI pin writer tests passed.'
