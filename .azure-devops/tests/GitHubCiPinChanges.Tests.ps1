# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubCiPinChanges.ps1')

$repository = [IO.Directory]::CreateTempSubdirectory('pr-metrics-pin-changes-test-')
try
{
    $null = & git -C $repository.FullName init --quiet
    $workflow = Join-Path -Path $repository.FullName -ChildPath '.github' -AdditionalChildPath 'workflows', 'build.yml'
    [void] [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($workflow))
    $sha = 'a' * 40
    $before = @"
jobs:
  build:
    permissions:
      contents: read
    steps:
      - uses: actions/setup-node@$sha # v7.0.0
        with:
          node-version: 24.18.0
      - run: |
          gh extension install github/gh-aw --pin v1.0.1

"@
    [IO.File]::WriteAllText($workflow, $before.Replace("`r`n", "`n"))
    $generatedLock = Join-Path -Path ([IO.Path]::GetDirectoryName($workflow)) -ChildPath 'update-ci-dependencies.lock.yml'
    [IO.File]::WriteAllText($generatedLock, "original lock`n")
    $agent = Join-Path -Path ([IO.Path]::GetDirectoryName($workflow)) -ChildPath 'update-ci-dependencies.md'
    [IO.File]::WriteAllText($agent, "---`nsteps:`n  - run: |`n      gh extension install github/gh-aw --pin v1.0.1`n---`n")
    $docs = Join-Path -Path $repository.FullName -ChildPath 'docs'
    [void] [IO.Directory]::CreateDirectory($docs)
    [IO.File]::WriteAllText((Join-Path -Path $docs -ChildPath 'dependency-management.md'), "### Agentic Workflow Compilation`n``````bash`ngh extension install github/gh-aw --pin v1.0.1`n```````n")
    $null = & git -C $repository.FullName -c core.autocrlf=false add --all
    $null = & git -C $repository.FullName -c user.email=fixture@example.invalid -c user.name=Fixture -c commit.gpgSign=false commit --quiet -m 'Pin fixture'
    $sourceSha = & git -C $repository.FullName rev-parse HEAD
    $gitDir = Join-Path -Path $repository.FullName -ChildPath '.git'
    $patch = Join-Path -Path $repository.FullName -ChildPath 'pin.patch'

    [IO.File]::WriteAllText($workflow, $before.Replace('24.18.0', '24.18.1').Replace("`r`n", "`n"))
    & git -C $repository.FullName -c core.autocrlf=false diff --binary > $patch
    $result = Get-GitHubCiPinValidatedChange -RepositoryDirectory $gitDir -SourceSha $sourceSha -PatchPath $patch -TrustedNodeVersion '24.18.1'
    if ($result.Additions.Count -ne 1 -or $result.Additions[0].path -cne '.github/workflows/build.yml')
    {
        throw 'Pin validation must return only the approved file change for the same base.'
    }

    [IO.File]::WriteAllText($workflow, $before.Replace('--pin v1.0.1', '--pin v1.1.0').Replace("`r`n", "`n"))
    & git -C $repository.FullName -c core.autocrlf=false diff --binary > $patch
    try
    {
        $null = Get-GitHubCiPinValidatedChange -RepositoryDirectory $gitDir -SourceSha $sourceSha -PatchPath $patch -TrustedNodeVersion '24.18.1'
        throw 'A compiler upgrade in only the Build workflow passed validation.'
    }
    catch
    {
        if ($_.Exception.Message -cnotlike 'The CI pin compiler version in * does not match v1.1.0.')
        {
            throw
        }
    }

    [IO.File]::WriteAllText($workflow, $before.Replace('contents: read', 'contents: write').Replace("`r`n", "`n"))
    & git -C $repository.FullName -c core.autocrlf=false diff --binary > $patch
    try
    {
        $null = Get-GitHubCiPinValidatedChange -RepositoryDirectory $gitDir -SourceSha $sourceSha -PatchPath $patch -TrustedNodeVersion '24.18.1'
        throw 'A permission change from an otherwise valid Git patch passed the pin policy.'
    }
    catch
    {
        if ($_.Exception.Message -cnotlike '*changes content outside the permitted pin*')
        {
            throw
        }
    }

    [IO.File]::WriteAllText($workflow, $before.Replace("`r`n", "`n"))
    [IO.File]::WriteAllText($generatedLock, "unverified generated lock`n")
    & git -C $repository.FullName -c core.autocrlf=false diff --binary > $patch
    try
    {
        $null = Get-GitHubCiPinValidatedChange -RepositoryDirectory $gitDir -SourceSha $sourceSha -PatchPath $patch -TrustedNodeVersion '24.18.1'
        throw 'A generated lock change survived with no compiler verification.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'Generated CI pin files require an independent compile from a protected source.')
        {
            throw
        }
    }
}
finally
{
    Remove-Item -LiteralPath $repository.FullName -Recurse -Force
}

Write-Output -InputObject 'GitHub CI pin change tests passed.'
