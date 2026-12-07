# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

param([switch] $RunCanary)

Set-StrictMode -Version Latest

function Assert-GitHubArtifactRead
{
    param
    (
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Metadata,
        [Parameter(Mandatory)]
        [long] $ArtifactId,
        [Parameter(Mandatory)]
        [long] $RunId,
        [Parameter(Mandatory)]
        [string] $ArchivePath
    )

    if ($Metadata['id'] -ne $ArtifactId -or
        $Metadata['workflow_run'] -isnot [System.Collections.IDictionary] -or
        $Metadata['workflow_run']['id'] -ne $RunId)
    {
        throw 'Artifact metadata does not match the requested run and artifact.'
    }

    if ($Metadata['expired'] -isnot [bool] -or $Metadata['expired'] -or
        $Metadata['digest'] -isnot [string] -or $Metadata['digest'] -cnotmatch '\Asha256:[0-9a-f]{64}\z')
    {
        throw 'Artifact is expired or has no valid GitHub digest.'
    }

    $hash = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    if ("sha256:$hash" -cne $Metadata['digest'])
    {
        throw 'Artifact ZIP digest does not match GitHub metadata.'
    }
}

function Invoke-GitHubArtifactReadCanary
{
    param
    (
        [Parameter(Mandatory)]
        [long] $ArtifactId,
        [Parameter(Mandatory)]
        [long] $RunId
    )

    if ($ArtifactId -le 0 -or $RunId -le 0)
    {
        throw 'Artifact ID and run ID must be positive.'
    }

    $endpoint = "repos/microsoft/PR-Metrics/actions/artifacts/$ArtifactId"
    $json = & gh api --hostname github.com $endpoint
    if ($LASTEXITCODE -ne 0)
    {
        throw "Unable to read GitHub artifact metadata for $ArtifactId."
    }

    $metadata = $json | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    $archive = [System.IO.Path]::GetTempFileName()
    try
    {
        Save-GitHubWriteArtifact -Metadata $metadata -ArtifactId $ArtifactId -RunId $RunId -ArchivePath $archive -MaxBytes 100MB
        Write-Output -InputObject "Verified GitHub artifact $ArtifactId from run $RunId."
    }
    finally
    {
        Remove-Item -LiteralPath $archive -ErrorAction Stop
    }
}

function Save-GitHubWriteArtifact
{
    param
    (
        [System.Collections.IDictionary] $Metadata,
        [long] $ArtifactId,
        [long] $RunId,
        [string] $ArchivePath,
        [long] $MaxBytes
    )

    if ($PSVersionTable.PSVersion -lt [version] '7.4')
    {
        throw 'PowerShell 7.4 or later is required to download the ZIP without changing its bytes.'
    }

    if ($ArtifactId -le 0 -or $RunId -le 0 -or $Metadata['id'] -ne $ArtifactId -or
        $Metadata['workflow_run'] -isnot [System.Collections.IDictionary] -or $Metadata['workflow_run']['id'] -ne $RunId -or
        $Metadata['expired'] -isnot [bool] -or $Metadata['expired'] -or
        $Metadata['size_in_bytes'] -isnot [long] -or $Metadata['size_in_bytes'] -le 0 -or $Metadata['size_in_bytes'] -gt $MaxBytes -or
        $Metadata['digest'] -cnotmatch '\Asha256:[0-9a-f]{64}\z')
    {
        throw "Artifact $ArtifactId has invalid metadata, is expired, or exceeds its size limit."
    }

    & gh api --hostname github.com "repos/microsoft/PR-Metrics/actions/artifacts/$ArtifactId/zip" > $ArchivePath
    if ($LASTEXITCODE -ne 0)
    {
        throw "Unable to download GitHub artifact $ArtifactId. Verify the credential has Actions read access."
    }

    if ((Get-Item -LiteralPath $ArchivePath -ErrorAction Stop).Length -ne $Metadata['size_in_bytes'])
    {
        throw "Downloaded GitHub artifact $ArtifactId does not match the advertised size."
    }

    Assert-GitHubArtifactRead -Metadata $Metadata -ArtifactId $ArtifactId -RunId $RunId -ArchivePath $ArchivePath
}

if ($RunCanary)
{
    $ErrorActionPreference = 'Stop'
    if ([string]::IsNullOrWhiteSpace($env:GH_TOKEN) -or $env:GH_TOKEN.StartsWith('$('))
    {
        throw 'The canary did not receive the GitHub App token.'
    }

    Invoke-GitHubArtifactReadCanary -ArtifactId $env:CANARY_ARTIFACT_ID -RunId $env:CANARY_RUN_ID
}
