# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubReleasePublish.ps1')

function Invoke-GitHubReleaseWriteApi
{
    param([string] $Path, [hashtable] $Body, [string] $Method, [switch] $Paginate)

    switch -Wildcard ($Path)
    {
        '*/contents/*' { return @{ encoding = 'base64'; content = 'MS44LjQK' } }
        '*/git/matching-refs/*' { return @{ ref = 'refs/tags/v1.8.4' } }
        '*/commits/v1.8.4' { return @{ sha = $tagTarget } }
        '*/releases?per_page=100'
        {
            if (-not $Paginate) { throw 'Expected to search all release pages.' }
            return $existingRelease
        }
        '*/releases/123'
        {
            if ($Method -cne 'PATCH' -or $Body.draft -ne $false -or $Body.discussion_category_name -cne 'Releases')
            {
                throw 'Expected to publish the reconciled draft together with its discussion.'
            }

            $existingRelease.draft = $false
            $existingRelease['discussion_url'] = 'https://github.com/microsoft/PR-Metrics/discussions/456'
            return $existingRelease
        }
        default { throw "Unexpected GitHub release API call at '$Path'." }
    }
}

function Get-GitHubCompletedProducer
{
    param([string] $Operation, [long] $RunId, [long] $RunAttempt)

    if ($Operation -cne 'github-release' -or $RunId -ne 100L -or $RunAttempt -ne 2L -or $env:GH_TOKEN -cne 'fixture-reader')
    {
        throw 'Expected to verify the exact completed attempt using the reader.'
    }

    return [pscustomobject]@{ SourceSha = $tagTarget; Artifact = @{ id = 300L } }
}

function Save-GitHubWriteArtifact
{
    param([hashtable] $Metadata, [long] $ArtifactId, [long] $RunId, [string] $ArchivePath, [long] $MaxBytes)

    if ($Metadata.id -ne $ArtifactId -or $RunId -ne 100L -or $MaxBytes -le 0 -or $env:GH_TOKEN -cne 'fixture-reader')
    {
        throw 'Expected to download the verified artifact using the reader.'
    }

    [IO.File]::Copy($fixtureArchivePath, $ArchivePath, $true)
}

function Assert-GitHubReleaseAssetSignature
{
    param([hashtable] $Assets, [string] $SourceSha)

    if ($Assets.Count -ne 3 -or $SourceSha -cne $tagTarget -or $env:GH_TOKEN -cne 'fixture-reader')
    {
        throw 'Expected to verify all assets before using the writer.'
    }

    if (-not $signatureValid)
    {
        throw 'Fixture signature did not verify.'
    }
}

$directory = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ([guid]::NewGuid().ToString())
[void] [IO.Directory]::CreateDirectory($directory)
try
{
    $files = @('ms-omex.PRMetrics.vsix', 'ms-omex.PRMetrics.vsix.sigstore.json', 'ms-omex.PRMetrics.sbom.cdx.json')
    foreach ($entry in @($null, 'unrelated.txt'))
    {
        $archive = Join-Path -Path $directory -ChildPath "$([guid]::NewGuid()).zip"
        $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Create)
        try
        {
            foreach ($name in @($files + $entry | Where-Object { $_ }))
            {
                $stream = $zip.CreateEntry($name).Open()
                try
                {
                    $stream.WriteByte(42)
                }
                finally
                {
                    $stream.Dispose()
                }
            }
        }
        finally
        {
            $zip.Dispose()
        }

        $destination = Join-Path -Path $directory -ChildPath ([guid]::NewGuid().ToString())
        [void] [IO.Directory]::CreateDirectory($destination)
        if ($null -eq $entry)
        {
            $assets = Read-GitHubReleasePublishArchive -ArchivePath $archive -Destination $destination
            if ($assets.Count -ne 3 -or [IO.File]::ReadAllBytes($assets[$files[0]])[0] -ne 42)
            {
                throw 'Expected the three signed release files with their original bytes.'
            }

            $digest = (Get-FileHash -LiteralPath $assets[$files[0]] -Algorithm SHA256).Hash.ToLowerInvariant()
            $uploaded = @(@{ name = $files[0]; state = 'uploaded'; digest = "sha256:$digest" })
            $missing = @(Get-GitHubReleaseMissingAsset -Assets $assets -Uploaded $uploaded)
            if ($missing.Count -ne 2 -or $assets[$files[0]] -cin $missing)
            {
                throw 'A partial release should resume with only the missing assets.'
            }

            $uploaded[0].digest = 'sha256:' + ('a' * 64)
            try
            {
                $null = Get-GitHubReleaseMissingAsset -Assets $assets -Uploaded $uploaded
                throw 'Expected to reject a conflicting existing asset.'
            }
            catch
            {
                if ($_.Exception.Message -cne "GitHub release asset '$($files[0])' conflicts with the verified bytes.")
                {
                    throw
                }
            }

            $tagTarget = 'a' * 40
            $existingRelease = @{
                id = 123L; author = @{ id = 288118622L }; draft = $true
                tag_name = 'v1.8.4'; target_commitish = $tagTarget
                assets = @(foreach ($name in $assets.Keys)
                {
                    $sha256 = (Get-FileHash -LiteralPath $assets[$name] -Algorithm SHA256).Hash.ToLowerInvariant()
                    @{ name = $name; state = 'uploaded'; digest = "sha256:$sha256" }
                })
            }
            if ((Publish-GitHubSignedRelease -SourceSha $tagTarget -Assets $assets) -ne 123L -or $existingRelease.draft)
            {
                throw 'A matching draft with all three assets must publish without uploading again.'
            }

            $fixtureArchivePath = $archive
            $previousToken = $env:GH_TOKEN
            try
            {
                $env:GH_TOKEN = 'fixture-reader'
                $signatureValid = $false
                try
                {
                    $null = Invoke-GitHubSignedReleaseWork -RunId 100 -RunAttempt 2 -WriteToken 'fixture-writer'
                    throw 'A failed verification must stop the release.'
                }
                catch
                {
                    if ($_.Exception.Message -cne 'Fixture signature did not verify.' -or $env:GH_TOKEN -cne 'fixture-reader')
                    {
                        throw
                    }
                }

                $signatureValid = $true
                if ((Invoke-GitHubSignedReleaseWork -RunId 100 -RunAttempt 2 -WriteToken 'fixture-writer') -ne 123L -or
                    $env:GH_TOKEN -cne 'fixture-reader')
                {
                    throw 'A verified completed run must publish and restore the read credential.'
                }
            }
            finally
            {
                $env:GH_TOKEN = $previousToken
            }

            $tagTarget = 'b' * 40
            try
            {
                $null = Publish-GitHubSignedRelease -SourceSha ('a' * 40) -Assets $assets
                throw 'A release with a conflicting tag was accepted.'
            }
            catch
            {
                if ($_.Exception.Message -cne 'The existing tag v1.8.4 points to a different commit.')
                {
                    throw
                }
            }
        }
        else
        {
            try
            {
                $null = Read-GitHubReleasePublishArchive -ArchivePath $archive -Destination $destination
                throw 'An unexpected archive entry was accepted.'
            }
            catch
            {
                if ($_.Exception.Message -cne 'The release ZIP must contain only the three expected assets.' -or
                    @(Get-ChildItem -LiteralPath $destination).Count -ne 0)
                {
                    throw
                }
            }
        }
    }
}
finally
{
    [IO.Directory]::Delete($directory, $true)
}

Write-Output -InputObject 'GitHub release publisher tests passed.'
