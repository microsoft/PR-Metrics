# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubArtifactRead.ps1'
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf))
{
    throw 'The artifact read verifier is not implemented.'
}

. $scriptPath

$metadata = @{
    id           = 20L
    expired      = $false
    digest       = 'sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
    workflow_run = @{ id = 30L }
}
$archive = [System.IO.Path]::GetTempFileName()
try
{
    [System.IO.File]::WriteAllBytes($archive, [System.Text.Encoding]::ASCII.GetBytes('abc'))
    Assert-GitHubArtifactRead -Metadata $metadata -ArtifactId 20 -RunId 30 -ArchivePath $archive

    $cases = @(
        @{ RunId = 31; ArtifactId = 20; Message = 'Artifact metadata does not match the requested run and artifact.' },
        @{ RunId = 30; ArtifactId = 21; Message = 'Artifact metadata does not match the requested run and artifact.' },
        @{ RunId = 30; ArtifactId = 20; Message = 'Artifact ZIP digest does not match GitHub metadata.'; Tamper = $true }
    )
    foreach ($case in $cases)
    {
        if ($case['Tamper'])
        {
            [System.IO.File]::WriteAllBytes($archive, [System.Text.Encoding]::ASCII.GetBytes('abcd'))
        }

        try
        {
            Assert-GitHubArtifactRead -Metadata $metadata -ArtifactId $case.ArtifactId -RunId $case.RunId -ArchivePath $archive
            throw 'Expected artifact verification to fail.'
        }
        catch
        {
            if ($_.Exception.Message -cne $case.Message)
            {
                throw
            }
        }
    }
}
finally
{
    Remove-Item -LiteralPath $archive
}

Write-Output -InputObject 'Artifact read verifier tests passed.'
