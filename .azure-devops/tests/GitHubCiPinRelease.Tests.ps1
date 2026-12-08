# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubCiPinRelease.ps1')

$script:verifiedCommit = 'a' * 40
$script:annotatedTag = 'b' * 40
$script:releaseDraft = $false
$script:copilotDigest = 'c' * 64

function Get-GitHubProducerApi
{
    param([string] $Path)

    switch -CaseSensitive ($Path)
    {
        'repos/actions/checkout/releases/tags/v7.0.1' { return @{ tag_name = 'v7.0.1'; draft = $script:releaseDraft; prerelease = $false } }
        'repos/actions/checkout/git/ref/tags/v7.0.1' { return @{ ref = 'refs/tags/v7.0.1'; object = @{ sha = $script:annotatedTag; type = 'tag' } } }
        "repos/actions/checkout/git/tags/$script:annotatedTag" { return @{ sha = $script:annotatedTag; object = @{ sha = $script:verifiedCommit; type = 'commit' } } }
        'repos/github/copilot-cli/releases/tags/v1.1.0'
        {
            return @{
                tag_name = 'v1.1.0'; draft = $false; prerelease = $false
                assets = @(
                    @{ name = 'SHA256SUMS.txt'; state = 'uploaded'; digest = "sha256:$script:copilotDigest" }
                    @{ name = 'copilot-linux-x64.tar.gz'; state = 'uploaded'; digest = 'sha256:' + ('b' * 64) }
                )
            }
        }
        default { throw "Unexpected metadata lookup '$Path'." }
    }
}

Assert-GitHubCiPinActionRelease -Repository 'actions/checkout' -Tag 'v7.0.1' -ExpectedCommit $script:verifiedCommit
try
{
    Assert-GitHubCiPinActionRelease -Repository 'actions/checkout' -Tag 'v7.0.1' -ExpectedCommit $script:annotatedTag
    throw 'The tag object SHA was accepted as an action commit.'
}
catch
{
    if ($_.Exception.Message -cne 'The action pin does not match the stable release commit for actions/checkout@v7.0.1.')
    {
        throw
    }
}

$script:releaseDraft = $true
try
{
    Assert-GitHubCiPinActionRelease -Repository 'actions/checkout' -Tag 'v7.0.1' -ExpectedCommit $script:verifiedCommit
    throw 'An unreleased action version was accepted.'
}
catch
{
    if ($_.Exception.Message -cne 'No stable GitHub release exists for actions/checkout@v7.0.1.')
    {
        throw
    }
}

Assert-GitHubCiPinCopilotRelease -Tag 'v1.1.0' -ChecksumDigest $script:copilotDigest
try
{
    Assert-GitHubCiPinCopilotRelease -Tag 'v1.1.0' -ChecksumDigest ('b' * 64)
    throw 'The binary archive digest was accepted instead of the checksum manifest digest.'
}
catch
{
    if ($_.Exception.Message -cne 'The Copilot CLI pin does not match the official checksum manifest for v1.1.0.')
    {
        throw
    }
}

Write-Output -InputObject 'GitHub CI pin release tests passed.'
