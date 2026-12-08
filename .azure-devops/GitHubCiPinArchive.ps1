# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubAppWriteProducer.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubArtifactRead.ps1')

function Read-GitHubCiPinArchive
{
    param([Parameter(Mandatory)] [string] $ArchivePath, [switch] $RequestOnly)

    $metadataName = if ($RequestOnly) { 'request.json' } else { 'proposal.json' }
    $expectedNames = @(if ($RequestOnly) { $metadataName } else { $metadataName; 'ci-pins.patch' })
    $files = @{}
    $zip = [IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try
    {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
        if ($names.Count -ne $expectedNames.Count -or @($expectedNames | Where-Object { $_ -cnotin $names }).Count -ne 0)
        {
            if ($RequestOnly)
            {
                throw 'The CI pin receipt ZIP must contain only request.json.'
            }

            throw 'The CI pin ZIP must contain only proposal.json and ci-pins.patch.'
        }

        foreach ($entry in $zip.Entries)
        {
            $limit = if ($entry.FullName -ceq $metadataName) { 1KB } else { 4MB }
            if ($entry.Length -le 0 -or $entry.Length -gt $limit)
            {
                throw 'A CI pin input exceeds its allowed size or is empty.'
            }

            $bytes = [byte[]]::new([int] $entry.Length)
            $stream = $entry.Open()
            try
            {
                $stream.ReadExactly($bytes)
                if ($stream.ReadByte() -ne -1)
                {
                    throw 'A CI pin input does not match its ZIP directory length.'
                }
            }
            finally
            {
                $stream.Dispose()
            }

            $files[$entry.FullName] = $bytes
        }
    }
    finally
    {
        $zip.Dispose()
    }

    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $metadata = $encoding.GetString($files[$metadataName]) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if ($metadata -isnot [System.Collections.IDictionary] -or $metadata.Count -ne 3 -or
        $metadata['pullRequestNumber'] -isnot [long] -or $metadata['pullRequestNumber'] -le 0 -or
        $metadata['expectedHeadSha'] -isnot [string] -or $metadata['expectedHeadSha'] -cnotmatch '\A[0-9a-f]{40}\z' -or
        $metadata['refreshNumber'] -isnot [long] -or $metadata['refreshNumber'] -notin @(0L, 1L))
    {
        throw 'The CI pin ZIP does not identify an exact PR and head.'
    }

    return [pscustomobject]@{
        PullRequestNumber = $metadata['pullRequestNumber']
        ExpectedHeadSha = $metadata['expectedHeadSha']
        RefreshNumber = $metadata['refreshNumber']
        Patch = $files['ci-pins.patch']
    }
}

function Get-GitHubCiPinInput
{
    param
    (
        [Parameter(Mandatory)] [long] $RunId,
        [Parameter(Mandatory)] [long] $RunAttempt
    )

    $ErrorActionPreference = 'Stop'
    $request = Get-GitHubCiPinRunArtifact -RunId $RunId -RunAttempt $RunAttempt -RequestOnly
    if ($null -ne $request -and $request.Conclusion -cne 'success')
    {
        return $request
    }

    $proposal = Get-GitHubCiPinRunArtifact -RunId $RunId -RunAttempt $RunAttempt
    if ($null -eq $proposal)
    {
        return $request
    }

    if ($null -ne $request -and ($proposal.PullRequestNumber -ne $request.PullRequestNumber -or
        $proposal.ExpectedHeadSha -cne $request.ExpectedHeadSha -or $proposal.RefreshNumber -ne $request.RefreshNumber))
    {
        throw 'The CI pin proposal differs from its authenticated request.'
    }

    return $proposal
}

function Get-GitHubCiPinRunArtifact
{
    param([long] $RunId, [long] $RunAttempt, [switch] $RequestOnly)

    $producer = Get-GitHubCompletedProducer -Operation 'ci-pins' -RunId $RunId -RunAttempt $RunAttempt -PinRequest:$RequestOnly
    if ($null -eq $producer)
    {
        return
    }

    $limit = if ($RequestOnly) { 4KB } else { 5MB }
    $archive = [IO.Path]::GetTempFileName()
    try
    {
        Save-GitHubWriteArtifact -Metadata $producer.Artifact -ArtifactId $producer.Artifact['id'] `
            -RunId $RunId -ArchivePath $archive -MaxBytes $limit
        return Read-GitHubCiPinArchive -ArchivePath $archive -RequestOnly:$RequestOnly |
            Add-Member -NotePropertyName 'Conclusion' -NotePropertyValue $producer.Conclusion -PassThru
    }
    finally
    {
        Remove-Item -LiteralPath $archive -ErrorAction Stop
    }
}
