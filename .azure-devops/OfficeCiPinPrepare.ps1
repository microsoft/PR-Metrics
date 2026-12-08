# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubCiPinArchive.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubCiPinChanges.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'OfficeCiPinHandoff.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'workflow-scripts', 'GitHubCiPinProposal.ps1')

function Invoke-OfficeCiPinPrepare
{
    param
    (
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunAttempt,
        [Parameter(Mandatory)] [string] $ProtectedSourceSha,
        [Parameter(Mandatory)] [string] $TrustedNodeVersion,
        [Parameter(Mandatory)] [string] $Destination
    )

    $ErrorActionPreference = 'Stop'
    if (-not (Test-AutomationSha -Value $ProtectedSourceSha))
    {
        throw 'Preparing CI pins requires the exact protected Office source SHA.'
    }

    $proposal = Get-GitHubCiPinInput -RunId $RunId -RunAttempt $RunAttempt
    if ($null -eq $proposal)
    {
        return Write-OfficeCiPinHandoff -Path $Destination -RunId $RunId -RunAttempt $RunAttempt -NoProposal
    }

    $number = $proposal.PullRequestNumber
    $head = $proposal.ExpectedHeadSha
    $base = 'repos/microsoft/PR-Metrics'
    $pull = Get-GitHubProducerApi -Path "$base/pulls/$number"
    if (-not (Test-GitHubCiPinReleasePullRequest -PullRequest $pull -Number $number))
    {
        throw 'The verified CI pin input no longer identifies an eligible release PR.'
    }

    if ($pull['head']['sha'] -cne $head)
    {
        return Write-OfficeCiPinHandoff -Path $Destination -RunId $RunId -RunAttempt $RunAttempt -PullRequestNumber $number `
            -ExpectedHeadSha $head -RefreshNumber $proposal.RefreshNumber -Additions @() -Stale
    }

    if ($proposal.Conclusion -cne 'success')
    {
        throw 'The CI pin producer failed for the current release head.'
    }

    if ($null -eq $proposal.Patch)
    {
        return Write-OfficeCiPinHandoff -Path $Destination -RunId $RunId -RunAttempt $RunAttempt -NoProposal
    }

    $comparison = Get-GitHubProducerApi -Path "$base/compare/$ProtectedSourceSha...${head}?per_page=1"
    if ($comparison['merge_base_commit'] -isnot [System.Collections.IDictionary] -or
        -not (Test-AutomationSha -Value $comparison['merge_base_commit']['sha']))
    {
        throw 'GitHub did not identify a valid protected ancestor for the release PR.'
    }

    $protected = $comparison['merge_base_commit']['sha']
    $scratch = [IO.Directory]::CreateTempSubdirectory('pr-metrics-pin-prepare-')
    try
    {
        $environment = @{
            GIT_CONFIG_NOSYSTEM = '1'; GIT_NO_REPLACE_OBJECTS = '1'; GIT_TERMINAL_PROMPT = '0'
            GIT_CONFIG_GLOBAL = (Join-Path -Path $scratch.FullName -ChildPath 'no-global-config')
        }
        $repository = Join-Path -Path $scratch.FullName -ChildPath 'pins.git'
        [void] [IO.Directory]::CreateDirectory($repository)
        $null = Invoke-AutomationProcess -File 'git' -Directory $repository -Environment $environment -Arguments @('init', '--bare', '--quiet')
        $null = Invoke-AutomationProcess -File 'git' -Directory $repository -Environment $environment -Arguments @(
            "--git-dir=$repository", '-c', 'credential.helper=', '-c', 'protocol.file.allow=never', 'fetch',
            '--depth=1', '--no-tags', 'https://github.com/microsoft/PR-Metrics.git', $head, $protected
        )
        $patch = Join-Path -Path $scratch.FullName -ChildPath 'ci-pins.patch'
        [IO.File]::WriteAllBytes($patch, $proposal.Patch)
        $change = Get-GitHubCiPinValidatedChange -RepositoryDirectory $repository -SourceSha $head -PatchPath $patch `
            -TrustedNodeVersion $TrustedNodeVersion -CompilerContext @{ RepositoryDirectory = $repository; ProtectedSha = $protected }
        return Write-OfficeCiPinHandoff -Path $Destination -RunId $RunId -RunAttempt $RunAttempt -PullRequestNumber $number `
            -ExpectedHeadSha $head -RefreshNumber $proposal.RefreshNumber -Additions $change.Additions
    }
    finally
    {
        Remove-Item -LiteralPath $scratch.FullName -Recurse -Force
    }
}
