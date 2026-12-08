# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

function Write-OfficeCiPinHandoff
{
    [CmdletBinding(DefaultParameterSetName = 'Validated')]
    param
    (
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunAttempt,
        [Parameter(Mandatory, ParameterSetName = 'Validated')] [ValidateRange(1, [long]::MaxValue)] [long] $PullRequestNumber,
        [Parameter(Mandatory, ParameterSetName = 'Validated')] [ValidatePattern('\A[0-9a-f]{40}\z')] [string] $ExpectedHeadSha,
        [Parameter(Mandatory, ParameterSetName = 'Validated')] [AllowEmptyCollection()] [System.Collections.IDictionary[]] $Additions,
        [Parameter(ParameterSetName = 'Validated')] [ValidateRange(0, 1)] [int] $RefreshNumber,
        [Parameter(ParameterSetName = 'Validated')] [switch] $Stale,
        [Parameter(Mandatory, ParameterSetName = 'NoProposal')] [switch] $NoProposal
    )

    $result = @{
        schemaVersion = 1
        runId = $RunId
        runAttempt = $RunAttempt
        disposition = if ($NoProposal) { 'NoProposal' } elseif ($Stale) { 'Stale' } else { 'Validated' }
    }
    if (-not $NoProposal)
    {
        if ($Stale -and $Additions.Count -ne 0)
        {
            throw 'A stale CI pin handoff must not contain files.'
        }

        $result['pullRequestNumber'] = $PullRequestNumber
        $result['expectedHeadSha'] = $ExpectedHeadSha
        $result['additions'] = $Additions
        $result['refreshNumber'] = $RefreshNumber
    }

    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $bytes = $encoding.GetBytes(($result | ConvertTo-Json -Compress -Depth 5))
    if ($bytes.Length -gt 8MB)
    {
        throw 'The verified CI pin handoff exceeds its size limit.'
    }

    [IO.File]::WriteAllBytes($Path, $bytes)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Read-OfficeCiPinHandoff
{
    param
    (
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{64}\z')] [string] $Sha256,
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunAttempt
    )

    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file -isnot [IO.FileInfo] -or $file.Length -le 0 -or $file.Length -gt 8MB -or
        ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
    {
        throw 'The downloaded CI pin handoff is not a bounded regular file.'
    }

    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    if ($bytes.Length -ne $file.Length -or $digest -cne $Sha256)
    {
        throw 'The CI pin handoff does not match the trusted Office job digest.'
    }

    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $data = $encoding.GetString($bytes) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if ($data -isnot [System.Collections.IDictionary] -or $data['schemaVersion'] -ne 1 -or
        $data['runId'] -isnot [long] -or $data['runId'] -ne $RunId -or
        $data['runAttempt'] -isnot [long] -or $data['runAttempt'] -ne $RunAttempt)
    {
        throw 'The CI pin handoff does not match the discovered GitHub run attempt.'
    }

    if ($data['disposition'] -ceq 'NoProposal' -and $data.Count -eq 4)
    {
        return $data
    }

    if ($data['disposition'] -cnotin @('Validated', 'Stale') -or $data.Count -ne 8 -or
        $data['pullRequestNumber'] -isnot [long] -or $data['pullRequestNumber'] -le 0 -or
        $data['expectedHeadSha'] -isnot [string] -or $data['expectedHeadSha'] -cnotmatch '\A[0-9a-f]{40}\z' -or
        $data['refreshNumber'] -isnot [long] -or $data['refreshNumber'] -notin @(0L, 1L) -or
        $data['additions'] -isnot [array] -or ($data['disposition'] -ceq 'Stale' -and $data['additions'].Count -ne 0))
    {
        throw 'The verified CI pin handoff has an invalid target or validated file set.'
    }

    return $data
}
