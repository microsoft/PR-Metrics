# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubCiPinArchive.ps1')

$directory = [IO.Directory]::CreateTempSubdirectory('pr-metrics-pin-test-')
try
{
    $valid = Join-Path -Path $directory.FullName -ChildPath 'valid.zip'
    $invalid = Join-Path -Path $directory.FullName -ChildPath 'invalid.zip'
    $receipt = Join-Path -Path $directory.FullName -ChildPath 'receipt.zip'
    $sha = 'a' * 40
    $metadata = '{"pullRequestNumber":123,"expectedHeadSha":"' + $sha + '","refreshNumber":1}'
    $patch = [Text.Encoding]::UTF8.GetBytes("diff --git a/example b/example`n")
    foreach ($path in @($valid, $invalid, $receipt))
    {
        $zip = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Create)
        try
        {
            $entries = if ($path -ceq $receipt)
            {
                @{ 'request.json' = [Text.Encoding]::UTF8.GetBytes($metadata) }
            }
            else
            {
                @{
                    'proposal.json' = [Text.Encoding]::UTF8.GetBytes($metadata)
                    'ci-pins.patch' = $patch
                }
            }
            if ($path -ceq $invalid)
            {
                $entries['../extra'] = $patch
            }

            foreach ($name in $entries.Keys)
            {
                $stream = $zip.CreateEntry($name).Open()
                try
                {
                    $stream.Write($entries[$name])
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
    }

    $request = Read-GitHubCiPinArchive -ArchivePath $receipt -RequestOnly
    if ($request.PullRequestNumber -ne 123L -or $request.ExpectedHeadSha -cne $sha -or $request.RefreshNumber -ne 1L -or
        $null -ne $request.Patch)
    {
        throw 'A receipt must preserve only authenticated request metadata.'
    }

    try
    {
        $null = Read-GitHubCiPinArchive -ArchivePath $valid -RequestOnly
        throw 'A patch was accepted as receipt data.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The CI pin receipt ZIP must contain only request.json.')
        {
            throw
        }
    }

    $actual = Read-GitHubCiPinArchive -ArchivePath $valid
    if ($actual.PullRequestNumber -ne 123L -or $actual.ExpectedHeadSha -cne $sha -or $actual.RefreshNumber -ne 1 -or
        [Convert]::ToHexString($actual.Patch) -cne [Convert]::ToHexString($patch))
    {
        throw 'The verified CI pin input must preserve the exact PR, head, and patch bytes.'
    }

    try
    {
        $null = Read-GitHubCiPinArchive -ArchivePath $invalid
        throw 'An unexpected ZIP path was accepted.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The CI pin ZIP must contain only proposal.json and ci-pins.patch.')
        {
            throw
        }
    }
}
finally
{
    $directory.Delete($true)
}

Write-Output -InputObject 'GitHub CI pin archive tests passed.'
