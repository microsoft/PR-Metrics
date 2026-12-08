# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'OfficeCiPinHandoff.ps1')

$file = [IO.Path]::GetTempFileName()
try
{
    $sha = 'a' * 40
    $content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('verified contents'))
    $digest = Write-OfficeCiPinHandoff -Path $file -RunId 918 -RunAttempt 2 -PullRequestNumber 123 `
        -ExpectedHeadSha $sha -Additions @(@{ path = '.github/workflows/build.yml'; contents = $content })
    $result = Read-OfficeCiPinHandoff -Path $file -Sha256 $digest -RunId 918 -RunAttempt 2
    if ($result['pullRequestNumber'] -ne 123L -or $result['expectedHeadSha'] -cne $sha -or
        $result['additions'].Count -ne 1 -or $result['additions'][0]['contents'] -cne $content)
    {
        throw 'The verified handoff did not preserve the exact pin files and target.'
    }

    try
    {
        $null = Read-OfficeCiPinHandoff -Path $file -Sha256 $digest -RunId 918 -RunAttempt 1
        throw 'The consumer accepted a valid handoff for a different attempt.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The CI pin handoff does not match the discovered GitHub run attempt.')
        {
            throw
        }
    }

    [IO.File]::AppendAllText($file, ' ')
    try
    {
        $null = Read-OfficeCiPinHandoff -Path $file -Sha256 $digest -RunId 918 -RunAttempt 2
        throw 'The consumer accepted a handoff after its bytes changed.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The CI pin handoff does not match the trusted Office job digest.')
        {
            throw
        }
    }
}
finally
{
    Remove-Item -LiteralPath $file
}

Write-Output -InputObject 'Office CI pin handoff tests passed.'
