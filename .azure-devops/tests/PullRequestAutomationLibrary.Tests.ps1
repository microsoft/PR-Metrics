# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', '.github', 'workflow-scripts', 'PullRequestAutomation.ps1'
. $scriptPath -Mode Library

$repository = [IO.Directory]::CreateTempSubdirectory('pr-metrics-patch-test-')
try
{
    $null = & git -C $repository.FullName init --bare --quiet
    if ($LASTEXITCODE -ne 0)
    {
        throw 'Unable to initialize the patch fixture.'
    }

    $emptyFile = Join-Path -Path $repository.FullName -ChildPath 'empty-tree'
    [IO.File]::WriteAllBytes($emptyFile, [byte[]]::new(0))
    $tree = & git "--git-dir=$($repository.FullName)" hash-object -t tree -w $emptyFile
    if ($LASTEXITCODE -ne 0)
    {
        throw 'Unable to create the patch fixture tree.'
    }

    $base = & git "--git-dir=$($repository.FullName)" -c user.email=fixture@example.invalid -c user.name=Fixture -c commit.gpgSign=false commit-tree $tree -m 'Patch fixture'
    if ($LASTEXITCODE -ne 0)
    {
        throw 'Unable to create the patch fixture commit.'
    }

    $patch = Join-Path -Path $repository.FullName -ChildPath 'fixture.patch'
    $contents = "diff --git a/build.txt b/build.txt`nnew file mode 100644`n--- /dev/null`n+++ b/build.txt`n@@ -0,0 +1 @@`n+patch data`n"
    [IO.File]::WriteAllText($patch, $contents)
    $changes = Get-GeneratedFileChange -RepositoryDirectory $repository.FullName -SourceSha $base -PatchPath $patch
    $blobPath = Join-Path -Path $repository.FullName -ChildPath 'blob'
    [IO.File]::WriteAllText($blobPath, "patch data`n")
    $blob = & git "--git-dir=$($repository.FullName)" hash-object -w --no-filters $blobPath
    $treeResult = Invoke-AutomationProcess -File 'git' -Arguments @("--git-dir=$($repository.FullName)", 'mktree') `
        -InputBytes ([Text.Encoding]::ASCII.GetBytes("100644 blob $blob`tbuild.txt`n"))
    $expectedTree = [Text.Encoding]::ASCII.GetString($treeResult).Trim()
    if ($changes.Additions.Count -ne 1 -or $changes.Additions[0].path -cne 'build.txt' -or
        $changes.Additions[0].contents -cne [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("patch data`n")) -or
        $changes.TreeSha -cne $expectedTree)
    {
        throw 'Azure must be able to reuse the existing Git patch conversion without loading a GitHub workflow context.'
    }
}
finally
{
    Remove-Item -LiteralPath $repository.FullName -Recurse -Force
}

$stream = [IO.MemoryStream]::new()
try
{
    $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $true)
    try
    {
        $entry = $zip.CreateEntry('generated-changes.patch').Open()
        try
        {
            $entry.Write([Text.Encoding]::UTF8.GetBytes('validated patch'))
        }
        finally
        {
            $entry.Dispose()
        }
    }
    finally
    {
        $zip.Dispose()
    }

    $script:fixtureZip = $stream.ToArray()
}
finally
{
    $stream.Dispose()
}

$script:fixtureArtifact = [pscustomobject]@{
    id = 300L; name = 'generated-changes-v2-2'; expired = $false
    created_at = [DateTimeOffset]::Parse('2026-12-04T10:00:10Z')
    size_in_bytes = $script:fixtureZip.Length
    digest = 'sha256:' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($script:fixtureZip)).ToLowerInvariant()
    workflow_run = [pscustomobject]@{ id = 100L; repository_id = 309438703L; head_repository_id = 309438703L; head_sha = 'a' * 40 }
}

function Get-AutomationPage
{
    param([string] $Path, [string] $Property)

    if ($Path -cne 'repos/microsoft/PR-Metrics/actions/runs/100/artifacts' -or $Property -cne 'artifacts')
    {
        throw 'Expected to read the exact run artifacts.'
    }

    return $script:fixtureArtifact
}

function Invoke-GitHubApi
{
    param([string] $Path)

    if ($Path -cne 'repos/microsoft/PR-Metrics') { throw 'Expected the PR Metrics repository.' }
    return [pscustomobject]@{ id = 309438703L }
}

function Invoke-AutomationProcess
{
    param([string] $File, [string[]] $Arguments)

    if ($File -cne 'gh' -or $Arguments[1] -cne 'repos/microsoft/PR-Metrics/actions/artifacts/300/zip')
    {
        throw 'Expected the verified artifact ID when downloading.'
    }

    return , $script:fixtureZip
}

$priorRepository = $env:GITHUB_REPOSITORY
try
{
    $env:GITHUB_REPOSITORY = 'microsoft/PR-Metrics'
    $artifact = @{
        RunId = 100; Name = 'generated-changes-v2-2'; HeadSha = 'a' * 40
        StartedAt = [DateTimeOffset]::Parse('2026-12-04T10:00:00Z')
        CompletedAt = [DateTimeOffset]::Parse('2026-12-04T10:00:15Z')
        EntryName = 'generated-changes.patch'
    }
    $result = Get-AutomationArtifact @artifact
    if (-not $result.Available -or [Text.Encoding]::UTF8.GetString($result.Bytes) -cne 'validated patch')
    {
        throw 'The verified ZIP must supply the original patch bytes.'
    }

    $script:fixtureArtifact.digest = 'sha256:' + ('0' * 64)
    try
    {
        $null = Get-AutomationArtifact @artifact
        throw 'A generated patch ZIP with the wrong digest was accepted.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'Automation artifact ZIP does not match the advertised size and digest.')
        {
            throw
        }
    }
}
finally
{
    $env:GITHUB_REPOSITORY = $priorRepository
}

Write-Output -InputObject 'Pull request automation library tests passed.'
