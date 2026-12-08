# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubReleaseWrite.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubAppWriteProducer.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubArtifactRead.ps1')

function Invoke-GitHubSignedReleaseWork
{
    param
    (
        [Parameter(Mandatory)]
        [long] $RunId,
        [Parameter(Mandatory)]
        [long] $RunAttempt,
        [Parameter(Mandatory)]
        [string] $WriteToken
    )

    $ErrorActionPreference = 'Stop'
    $readToken = $env:GH_TOKEN
    if ([string]::IsNullOrWhiteSpace($readToken) -or $readToken.StartsWith('$(') -or
        [string]::IsNullOrWhiteSpace($WriteToken) -or $WriteToken.StartsWith('$(') -or $WriteToken -ceq $readToken)
    {
        throw 'GitHub release publication requires separate read and write credentials.'
    }

    $producer = Get-GitHubCompletedProducer -Operation 'github-release' -RunId $RunId -RunAttempt $RunAttempt
    $temporary = [IO.Directory]::CreateTempSubdirectory('pr-metrics-release-')
    try
    {
        $archive = Join-Path -Path $temporary.FullName -ChildPath 'assets.zip'
        Save-GitHubWriteArtifact -Metadata $producer.Artifact -ArtifactId $producer.Artifact['id'] `
            -RunId $RunId -ArchivePath $archive -MaxBytes 120MB
        $assets = Read-GitHubReleasePublishArchive -ArchivePath $archive -Destination $temporary.FullName
        Assert-GitHubReleaseAssetSignature -Assets $assets -SourceSha $producer.SourceSha | Out-Host
        $env:GH_TOKEN = $WriteToken
        return Publish-GitHubSignedRelease -SourceSha $producer.SourceSha -Assets $assets
    }
    finally
    {
        $env:GH_TOKEN = $readToken
        $temporary.Delete($true)
    }
}

function Read-GitHubReleasePublishArchive
{
    param([string] $ArchivePath, [string] $Destination)

    $expected = @('ms-omex.PRMetrics.vsix', 'ms-omex.PRMetrics.vsix.sigstore.json', 'ms-omex.PRMetrics.sbom.cdx.json')
    $assets = @{}
    $zip = [IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try
    {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
        if ($names.Count -ne $expected.Count -or @($expected | Where-Object { $_ -cnotin $names }).Count -ne 0)
        {
            throw 'The release ZIP must contain only the three expected assets.'
        }

        foreach ($entry in $zip.Entries)
        {
            $limit = if ($entry.FullName -ceq $expected[0]) { 100MB } else { 10MB }
            if ($entry.Length -le 0 -or $entry.Length -gt $limit)
            {
                throw 'A release asset exceeds its allowed size or is empty.'
            }

            $path = Join-Path -Path $Destination -ChildPath $entry.FullName
            $source = $entry.Open()
            try
            {
                $output = [IO.File]::Open($path, [IO.FileMode]::CreateNew)
                try
                {
                    $buffer = [byte[]]::new(65536)
                    for ($remaining = $entry.Length; $remaining -gt 0; $remaining -= $count)
                    {
                        $count = [int] [Math]::Min($buffer.Length, $remaining)
                        $source.ReadExactly($buffer, 0, $count)
                        $output.Write($buffer, 0, $count)
                    }

                    if ($source.ReadByte() -ne -1)
                    {
                        throw 'A release asset does not match its ZIP directory length.'
                    }
                }
                finally
                {
                    $output.Dispose()
                }
            }
            finally
            {
                $source.Dispose()
            }

            $assets[$entry.FullName] = $path
        }
    }
    finally
    {
        $zip.Dispose()
    }

    return $assets
}

function Get-GitHubReleaseMissingAsset
{
    param([System.Collections.IDictionary] $Assets, [System.Collections.IDictionary[]] $Uploaded)

    $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($asset in $Uploaded)
    {
        $name = $asset['name']
        if ($name -cnotin $Assets.Keys -or -not $names.Add($name))
        {
            throw 'The existing GitHub release has an unexpected or duplicate asset.'
        }

        $digest = (Get-FileHash -LiteralPath $Assets[$name] -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
        if ($asset['state'] -cne 'uploaded' -or $asset['digest'] -cne "sha256:$digest")
        {
            throw "GitHub release asset '$name' conflicts with the verified bytes."
        }
    }

    foreach ($name in $Assets.Keys)
    {
        if (-not $names.Contains($name))
        {
            $Assets[$name]
        }
    }
}

function Publish-GitHubSignedRelease
{
    param
    (
        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $SourceSha,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Assets
    )

    $ErrorActionPreference = 'Stop'
    $repo = 'microsoft/PR-Metrics'
    $base = "repos/$repo"
    $marker = Invoke-GitHubReleaseWriteApi -Path "$base/contents/.github/release-publish-trigger.txt?ref=$SourceSha"
    if ($marker['encoding'] -cne 'base64' -or $marker['content'] -isnot [string])
    {
        throw 'GitHub did not return the release marker for the signed source.'
    }

    $version = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($marker['content'])).Trim()
    if ($version -cnotmatch '\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z')
    {
        throw 'The signed source has no valid release version marker.'
    }

    $tag = "v$version"
    $refs = @(Invoke-GitHubReleaseWriteApi -Path "$base/git/matching-refs/tags/$tag" |
            Where-Object { $_ -is [System.Collections.IDictionary] -and $_['ref'] -ceq "refs/tags/$tag" })
    if ($refs.Count -gt 1)
    {
        throw "GitHub returned ambiguous refs for release $tag."
    }

    if ($refs.Count -eq 1)
    {
        $commit = Invoke-GitHubReleaseWriteApi -Path "$base/commits/$tag"
        if ($commit['sha'] -cne $SourceSha)
        {
            throw "The existing tag $tag points to a different commit."
        }
    }

    $pages = Invoke-GitHubReleaseWriteApi -Path "$base/releases?per_page=100" -Paginate
    $found = @(foreach ($page in $pages) { $page | Where-Object { $_['tag_name'] -ceq $tag } })
    if ($found.Count -gt 1)
    {
        throw "GitHub returned multiple releases for $tag."
    }

    if ($found.Count -eq 0)
    {
        $notes = Invoke-GitHubReleaseWriteApi -Path "$base/releases/generate-notes" `
            -Body @{ tag_name = $tag; target_commitish = $SourceSha }
        $release = Invoke-GitHubReleaseWriteApi -Path "$base/releases" -Body @{
            tag_name = $tag; target_commitish = $SourceSha; name = "Release $tag"; body = $notes['body']; draft = $true
        }
    }
    else
    {
        $release = $found[0]
    }

    if ($release['tag_name'] -cne $tag -or $release['target_commitish'] -cne $SourceSha -or
        $release['author']['id'] -ne 288118622L -or $release['id'] -isnot [long] -or $release['id'] -le 0 -or
        $release['draft'] -isnot [bool])
    {
        throw "The GitHub release for $tag does not match the signed source and publisher."
    }

    $path = "$base/releases/$($release['id'])"
    $missing = @(Get-GitHubReleaseMissingAsset -Assets $Assets -Uploaded $release['assets'])
    if ($release['draft'])
    {
        if ($missing.Count -gt 0)
        {
            $null = & gh release upload $tag @missing --repo $repo
            if ($LASTEXITCODE -ne 0)
            {
                throw "Unable to upload the remaining verified assets for $tag."
            }

            $release = Invoke-GitHubReleaseWriteApi -Path $path
            $missing = @(Get-GitHubReleaseMissingAsset -Assets $Assets -Uploaded $release['assets'])
        }

        if ($missing.Count -ne 0)
        {
            throw "GitHub did not confirm all three release assets for $tag."
        }

        $release = Invoke-GitHubReleaseWriteApi -Path $path -Method PATCH `
            -Body @{ draft = $false; discussion_category_name = 'Releases' }
    }

    $target = Invoke-GitHubReleaseWriteApi -Path "$base/commits/$tag"
    if ($release['draft'] -ne $false -or $target['sha'] -cne $SourceSha -or
        $missing.Count -ne 0 -or $release['discussion_url'] -cnotmatch '\Ahttps://github\.com/microsoft/PR-Metrics/discussions/[1-9][0-9]*\z')
    {
        throw "GitHub did not confirm the published release and discussion for $tag."
    }

    return $release['id']
}

function Assert-GitHubReleaseAssetSignature
{
    param([System.Collections.IDictionary] $Assets, [string] $SourceSha)

    if ($SourceSha -cnotmatch '\A[0-9a-f]{40}\z')
    {
        throw 'A verified GitHub release source SHA is required.'
    }

    $vsix = $Assets['ms-omex.PRMetrics.vsix']
    & gh attestation verify $vsix --repo microsoft/PR-Metrics `
        --cert-identity 'https://github.com/microsoft/PR-Metrics/.github/workflows/release-publish.yml@refs/heads/main' `
        --source-digest $SourceSha --deny-self-hosted-runners
    if ($LASTEXITCODE -ne 0)
    {
        throw 'The release build attestation did not verify.'
    }

    & cosign verify-blob $vsix --bundle $Assets['ms-omex.PRMetrics.vsix.sigstore.json'] `
        --certificate-identity 'https://github.com/microsoft/PR-Metrics/.github/workflows/release-publish.yml@refs/heads/main' `
        --certificate-oidc-issuer 'https://token.actions.githubusercontent.com'
    if ($LASTEXITCODE -ne 0)
    {
        throw 'The release Sigstore signature did not verify.'
    }
}
