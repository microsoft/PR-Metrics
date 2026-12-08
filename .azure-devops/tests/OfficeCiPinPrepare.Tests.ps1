# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'OfficeCiPinPrepare.ps1')

$script:currentProposal = $null

function Get-GitHubCiPinInput
{
    param([long] $RunId, [long] $RunAttempt)

    if ($RunId -ne 100 -or $RunAttempt -ne 2)
    {
        throw 'Preparation must read the exact completed CI pin attempt.'
    }

    return $script:currentProposal
}

function Get-GitHubProducerApi
{
    param([string] $Path)

    if ($Path -cne 'repos/microsoft/PR-Metrics/pulls/123')
    {
        throw 'A stale proposal must stop before fetching Git data or compiling.'
    }

    return @{
        number = 123L; state = 'open'; user = @{ id = 288118622L }
        base = @{ ref = 'main'; repo = @{ id = 309438703L } }
        head = @{ ref = 'release/v1.8.5'; repo = @{ id = 309438703L }; sha = 'b' * 40 }
        labels = @(@{ name = 'release' })
    }
}

$file = [IO.Path]::GetTempFileName()
try
{
    $prepareParams = @{
        RunId = 100L; RunAttempt = 2L; ProtectedSourceSha = 'c' * 40; TrustedNodeVersion = '24.18.1'; Destination = $file
    }
    $digest = Invoke-OfficeCiPinPrepare @prepareParams
    $record = Read-OfficeCiPinHandoff -Path $file -Sha256 $digest -RunId 100 -RunAttempt 2
    if ($record['disposition'] -cne 'NoProposal')
    {
        throw 'A verified no-op must make no pin change in Office.'
    }

    $script:currentProposal = [pscustomobject]@{
        PullRequestNumber = 123L; ExpectedHeadSha = 'a' * 40; RefreshNumber = 0; Patch = [byte[]] @(1); Conclusion = 'success'
    }
    $digest = Invoke-OfficeCiPinPrepare @prepareParams
    $record = Read-OfficeCiPinHandoff -Path $file -Sha256 $digest -RunId 100 -RunAttempt 2
    if ($record['disposition'] -cne 'Stale' -or $record['pullRequestNumber'] -ne 123L -or
        $record['expectedHeadSha'] -cne ('a' * 40) -or $record['refreshNumber'] -ne 0 -or $record['additions'].Count -ne 0)
    {
        throw 'A stale proposal must pass only the trusted retry context, never its original patch.'
    }

    $script:currentProposal = [pscustomobject]@{
        PullRequestNumber = 123L; ExpectedHeadSha = 'a' * 40; RefreshNumber = 0; Patch = $null; Conclusion = 'failure'
    }
    $digest = Invoke-OfficeCiPinPrepare @prepareParams
    $record = Read-OfficeCiPinHandoff -Path $file -Sha256 $digest -RunId 100 -RunAttempt 2
    if ($record['disposition'] -cne 'Stale' -or $record['additions'].Count -ne 0)
    {
        throw 'A stale authenticated request with no exported patch must remain recoverable.'
    }

    $script:currentProposal.ExpectedHeadSha = 'b' * 40
    try
    {
        $null = Invoke-OfficeCiPinPrepare @prepareParams
        throw 'A failed producer for the current head was accepted.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The CI pin producer failed for the current release head.')
        {
            throw
        }
    }

    $script:currentProposal.Conclusion = 'success'
    $digest = Invoke-OfficeCiPinPrepare @prepareParams
    $record = Read-OfficeCiPinHandoff -Path $file -Sha256 $digest -RunId 100 -RunAttempt 2
    if ($record['disposition'] -cne 'NoProposal')
    {
        throw 'An authenticated request for the current head without a proposal must be a no-op.'
    }
}
finally
{
    Remove-Item -LiteralPath $file
}

Write-Output -InputObject 'Office CI pin preparation tests passed.'
