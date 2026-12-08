# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubAppWriteProducer.ps1')

function Assert-GitHubCiPinActionRelease
{
    param
    (
        [Parameter(Mandatory)] [string] $Repository,
        [Parameter(Mandatory)] [string] $Tag,
        [Parameter(Mandatory)] [string] $ExpectedCommit
    )

    $shaPattern = '\A[0-9a-f]{40}\z'
    if ($Repository -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}\z' -or
        $Repository.Split('/')[1] -in @('.', '..') -or
        $Tag -cnotmatch '\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z' -or
        $ExpectedCommit -cnotmatch $shaPattern)
    {
        throw 'An action pin requires a fixed GitHub repository, stable version tag, and full commit SHA.'
    }

    $base = "repos/$Repository"
    $release = Get-GitHubProducerApi -Path "$base/releases/tags/$Tag"
    if ($release['tag_name'] -cne $Tag -or
        $release['draft'] -isnot [bool] -or $release['draft'] -or
        $release['prerelease'] -isnot [bool] -or $release['prerelease'])
    {
        throw "No stable GitHub release exists for $Repository@$Tag."
    }

    $reference = Get-GitHubProducerApi -Path "$base/git/ref/tags/$Tag"
    if ($reference['ref'] -cne "refs/tags/$Tag")
    {
        throw "GitHub did not return the exact tag for $Repository@$Tag."
    }

    $object = $reference['object']
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($depth = 0; $depth -lt 8; $depth++)
    {
        if ($object -isnot [System.Collections.IDictionary] -or $object['sha'] -cnotmatch $shaPattern)
        {
            break
        }

        if ($object['type'] -ceq 'commit' -and $object['sha'] -ceq $ExpectedCommit)
        {
            return
        }

        if ($object['type'] -cne 'tag' -or -not $seen.Add($object['sha']))
        {
            break
        }

        $annotated = Get-GitHubProducerApi -Path "$base/git/tags/$($object['sha'])"
        if ($annotated['sha'] -cne $object['sha'])
        {
            break
        }

        $object = $annotated['object']
    }

    throw "The action pin does not match the stable release commit for $Repository@$Tag."
}

function Assert-GitHubCiPinCopilotRelease
{
    param([Parameter(Mandatory)] [string] $Tag, [Parameter(Mandatory)] [string] $ChecksumDigest)

    if ($Tag -cnotmatch '\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z' -or
        $ChecksumDigest -cnotmatch '\A[0-9a-f]{64}\z')
    {
        throw 'A Copilot CLI pin requires a stable version and exact SHA-256 manifest digest.'
    }

    $release = Get-GitHubProducerApi -Path "repos/github/copilot-cli/releases/tags/$Tag"
    $manifest = @($release['assets'] | Where-Object { $_['name'] -ceq 'SHA256SUMS.txt' })
    if ($release['tag_name'] -cne $Tag -or $release['draft'] -isnot [bool] -or $release['draft'] -or
        $release['prerelease'] -isnot [bool] -or $release['prerelease'] -or $manifest.Count -ne 1 -or
        $manifest[0]['state'] -cne 'uploaded' -or $manifest[0]['digest'] -cne "sha256:$ChecksumDigest")
    {
        throw "The Copilot CLI pin does not match the official checksum manifest for $Tag."
    }
}
