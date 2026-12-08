# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'workflow-scripts', 'PullRequestAutomation.ps1') -Mode Library
. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubCiPinRelease.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubCiPinCompiler.ps1')

$script:ciPinPolicyPath = Join-Path -Path $PSScriptRoot -ChildPath 'github_ci_pin_policy.py'
$script:ciPinWorkflowSource = '.github/workflows/update-ci-dependencies.md'
$script:ciPinGeneratedPaths = @('.github/workflows/update-ci-dependencies.lock.yml', '.github/aw/actions-lock.json')

function Get-GitHubCiPinBaseBlob
{
    param([string] $RepositoryDirectory, [string] $SourceSha, [string] $Path)

    return , (Invoke-AutomationProcess -File 'git' -Directory $RepositoryDirectory `
            -Environment @{ GIT_CONFIG_NOSYSTEM = '1'; GIT_NO_REPLACE_OBJECTS = '1' } `
            -Arguments @("--git-dir=$RepositoryDirectory", 'cat-file', 'blob', "${SourceSha}:$Path"))
}

function Assert-GitHubCiPinGeneratedChange
{
    param
    (
        [string] $RepositoryDirectory,
        [string] $SourceSha,
        [object[]] $SourceChanges,
        [object[]] $Proposed,
        [System.Collections.IDictionary] $CompilerContext
    )

    if ($null -eq $CompilerContext -or -not (Test-AutomationSha -Value $CompilerContext['ProtectedSha']) -or
        $CompilerContext['RepositoryDirectory'] -isnot [string])
    {
        throw 'Generated CI pin files require an independent compile from a protected source.'
    }

    $scratch = [IO.Directory]::CreateTempSubdirectory('pr-metrics-pin-compile-')
    try
    {
        $trustedDirectory = $CompilerContext['RepositoryDirectory']
        $trustedSha = $CompilerContext['ProtectedSha']
        $archive = Join-Path -Path $scratch.FullName -ChildPath 'protected.zip'
        $null = Invoke-AutomationProcess -File 'git' -Directory $trustedDirectory `
            -Environment @{ GIT_CONFIG_NOSYSTEM = '1'; GIT_NO_REPLACE_OBJECTS = '1' } `
            -Arguments @("--git-dir=$trustedDirectory", 'archive', '--format=zip', "--output=$archive", $trustedSha, '--', '.github')
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $scratch.FullName)
        $null = Invoke-AutomationProcess -File 'git' -Directory $scratch.FullName -Arguments @('init', '--quiet')
        $null = Invoke-AutomationProcess -File 'git' -Directory $scratch.FullName `
            -Arguments @('remote', 'add', 'origin', 'https://github.com/microsoft/PR-Metrics.git')

        $baseline = @{}
        foreach ($path in @($script:ciPinWorkflowSource) + $script:ciPinGeneratedPaths)
        {
            $releaseBase = Get-GitHubCiPinBaseBlob -RepositoryDirectory $RepositoryDirectory -SourceSha $SourceSha -Path $path
            $protected = [IO.File]::ReadAllBytes((Join-Path -Path $scratch.FullName -ChildPath $path))
            if ([Convert]::ToBase64String($releaseBase) -cne [Convert]::ToBase64String($protected))
            {
                throw "The release base does not match protected compiler input '$path'."
            }

            if ($path -cin $script:ciPinGeneratedPaths)
            {
                $baseline[$path] = [Convert]::ToBase64String($protected)
            }
        }

        $utf8 = [Text.UTF8Encoding]::new($false, $true)
        foreach ($change in $SourceChanges)
        {
            if (-not $change.path.StartsWith('.github/', [StringComparison]::Ordinal))
            {
                continue
            }

            $path = Join-Path -Path $scratch.FullName -ChildPath $change.path
            if ($utf8.GetString([IO.File]::ReadAllBytes($path)) -cne $change.before)
            {
                throw "The release base does not match protected source '$($change.path)'."
            }

            [IO.File]::WriteAllBytes($path, $utf8.GetBytes($change.after))
        }

        $workflow = [IO.File]::ReadAllText((Join-Path -Path $scratch.FullName -ChildPath $script:ciPinWorkflowSource), $utf8)
        $pins = [regex]::Matches($workflow, '(?m)^ +gh extension install github/gh-aw --pin (v[0-9]+\.[0-9]+\.[0-9]+)\r?$')
        if ($pins.Count -ne 1)
        {
            throw 'The proposed workflow must declare exactly one stable CI pin compiler version.'
        }

        $tag = $pins[0].Groups[1].Value
        $compilerPath = $CompilerContext['Path']
        $compilerAsset = $CompilerContext['Asset']
        if ($null -eq $compilerPath -and $null -eq $compilerAsset)
        {
            if (-not $IsLinux -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64')
            {
                throw 'An automatic CI pin compiler download requires the supported Linux x64 Office agent.'
            }

            $compilerAsset = Get-GitHubCiPinCompilerAsset -Tag $tag -AssetName 'linux-amd64'
            $compilerPath = Join-Path -Path $scratch.FullName -ChildPath 'gh-aw'
            Invoke-WebRequest -Uri $compilerAsset.Url -OutFile $compilerPath
            $null = Invoke-AutomationProcess -File 'chmod' -Arguments @('+x', $compilerPath)
        }

        if ($compilerPath -isnot [string] -or $null -eq $compilerAsset -or $tag -cne $compilerAsset.Tag)
        {
            throw 'The verified CI pin compiler does not match the proposed workflow tool pin.'
        }

        Invoke-GitHubCiPinCompiler -CompilerPath $compilerPath -CompilerAsset $compilerAsset -WorkingDirectory $scratch.FullName
        Assert-GitHubCiPinCompilerOutput -Baseline $baseline -WorkingDirectory $scratch.FullName -Proposed $Proposed
    }
    finally
    {
        Remove-Item -LiteralPath $scratch.FullName -Recurse -Force
    }
}

function Get-GitHubCiPinValidatedChange
{
    param
    (
        [Parameter(Mandatory)] [string] $RepositoryDirectory,
        [Parameter(Mandatory)] [string] $SourceSha,
        [Parameter(Mandatory)] [string] $PatchPath,
        [Parameter(Mandatory)] [string] $TrustedNodeVersion,
        [System.Collections.IDictionary] $CompilerContext
    )

    $ErrorActionPreference = 'Stop'
    $changes = Get-GeneratedFileChange -RepositoryDirectory $RepositoryDirectory -SourceSha $SourceSha -PatchPath $PatchPath
    if ($changes.Deletions.Count -ne 0)
    {
        throw 'A CI pin proposal cannot delete files.'
    }

    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $generated = @($changes.Additions | Where-Object { $_.path -cin $script:ciPinGeneratedPaths })
    $sourceChanges = @(foreach ($change in $changes.Additions)
    {
        $path = $change.path
        if ($path -cin $script:ciPinGeneratedPaths)
        {
            continue
        }

        $before = Get-GitHubCiPinBaseBlob -RepositoryDirectory $RepositoryDirectory -SourceSha $SourceSha -Path $path
        @{
            path = $path
            before = $utf8.GetString($before)
            after = $utf8.GetString([Convert]::FromBase64String($change.contents))
        }
    })
    $request = @{ changes = $sourceChanges; trustedNodeVersion = $TrustedNodeVersion } | ConvertTo-Json -Compress -Depth 4
    $reply = Invoke-AutomationProcess -File 'python' -Arguments @('-B', $script:ciPinPolicyPath) -InputBytes $utf8.GetBytes($request)
    $policy = $utf8.GetString($reply) | ConvertFrom-Json -AsHashtable
    foreach ($pin in $policy['actionPins'])
    {
        Assert-GitHubCiPinActionRelease -Repository $pin['repository'] -Tag $pin['tag'] -ExpectedCommit $pin['commit']
    }

    $copilot = $policy['copilotPin']
    if ($null -ne $copilot)
    {
        Assert-GitHubCiPinCopilotRelease -Tag $copilot['tag'] -ChecksumDigest $copilot['checksumDigest']
    }

    $compilerTag = $policy['compilerTag']
    if ($null -ne $compilerTag)
    {
        $candidates = @{}
        foreach ($change in $sourceChanges)
        {
            $candidates[$change.path] = $change.after
        }

        foreach ($path in @($script:ciPinWorkflowSource, '.github/workflows/build.yml', 'docs/dependency-management.md'))
        {
            $text = if ($candidates.ContainsKey($path))
            {
                $candidates[$path]
            }
            else
            {
                $utf8.GetString((Get-GitHubCiPinBaseBlob -RepositoryDirectory $RepositoryDirectory -SourceSha $SourceSha -Path $path))
            }

            $installed = [regex]::Matches($text, '(?m)^ *gh extension install github/gh-aw --pin (v[0-9]+\.[0-9]+\.[0-9]+)\r?$')
            if ($installed.Count -ne 1 -or $installed[0].Groups[1].Value -cne $compilerTag)
            {
                throw "The CI pin compiler version in '$path' does not match $compilerTag."
            }
        }
    }

    if ($generated.Count -ne 0 -or $script:ciPinWorkflowSource -cin @($sourceChanges | ForEach-Object { $_.path }))
    {
        Assert-GitHubCiPinGeneratedChange -RepositoryDirectory $RepositoryDirectory -SourceSha $SourceSha `
            -SourceChanges $sourceChanges -Proposed $generated -CompilerContext $CompilerContext
    }

    return $changes
}
