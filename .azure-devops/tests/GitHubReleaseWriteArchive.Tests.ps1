# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'GitHubReleaseWrite.ps1'
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf))
{
    throw 'The Azure release writer is not implemented.'
}

. $scriptPath

$files = @{
    '.github/release-publish-trigger.txt' = "1.8.5`n"
    '.github/release-version.json' = '{"major":1,"minor":8,"patch":6}'
    'README.md' = 'PR-Metrics@v1.8.5'
    'package.json' = '{"version":"1.8.5"}'
    'package-lock.json' = '{"version":"1.8.5","packages":{"":{"version":"1.8.5"}}}'
    'src/task/Strings/resources.resjson/en-US/resources.resjson' = '{"title":"PR Metrics v1.8.5"}'
    'src/task/src/utilities/constants.ts' = "'PRMetrics/v1.8.5'"
    'src/task/task.json' = '{"version":{"Major":1,"Minor":8,"Patch":5}}'
    'src/task/task.loc.json' = '{"version":{"Major":1,"Minor":8,"Patch":5}}'
    'src/vss-extension.json' = '{"version":"1.8.5"}'
}

function Read-TestReleaseArchive
{
    param([hashtable] $Files, [string] $ArchivePath)

    $stream = [System.IO.MemoryStream]::new()
    try
    {
        $zip = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        try
        {
            foreach ($path in $Files.Keys)
            {
                $writer = [System.IO.StreamWriter]::new($zip.CreateEntry($path).Open())
                try
                {
                    $writer.Write($Files[$path])
                }
                finally
                {
                    $writer.Dispose()
                }
            }
        }
        finally
        {
            $zip.Dispose()
        }

        if ($ArchivePath)
        {
            [IO.File]::WriteAllBytes($ArchivePath, $stream.ToArray())
            return
        }

        $stream.Position = 0
        return Read-GitHubReleaseWriteArchive -Stream $stream -Version '1.8.5'
    }
    finally
    {
        $stream.Dispose()
    }
}

$result = Read-TestReleaseArchive -Files $files
$marker = @($result | Where-Object -Property path -CEQ -Value '.github/release-publish-trigger.txt')
if ($result.Count -ne 10 -or $marker.Count -ne 1 -or $marker[0].contents -cne 'MS44LjUK')
{
    throw 'Expected the signed-commit file changes to preserve the original marker bytes.'
}

$wrongVersion = $files.Clone()
$wrongVersion['package-lock.json'] = '{"version":"1.8.5","packages":{"":{"version":"1.8.4"}}}'
$unexpectedPath = $files.Clone()
$unexpectedPath.Remove('README.md')
$unexpectedPath['.github/workflows/release-initiate.yml'] = 'Unexpected workflow change'
foreach ($case in @(
        @{ files = $wrongVersion; message = 'Release manifests do not all target version 1.8.5.' },
        @{ files = $unexpectedPath; message = 'Release payload entries do not match the permitted files.' }
    ))
{
    try
    {
        $null = Read-TestReleaseArchive -Files $case.files
        throw 'Expected the release archive to be rejected.'
    }
    catch
    {
        if ($_.Exception.Message -cne $case.message)
        {
            throw
        }
    }
}

$changes = @(@{ path = '.github/release-publish-trigger.txt'; contents = 'MS44LjUK' })
$commit = @{
    author = @{ id = 288118622L }
    parents = @(@{ sha = ('a' * 40) })
    commit = @{ message = 'feat: release v1.8.5'; verification = @{ verified = $true; reason = 'valid' } }
    files = @(@{ filename = '.github/release-publish-trigger.txt'; status = 'modified'; sha = '8decb929b9863f778e6d141bfcbcb61978f4d5a3' })
}
if (-not (Test-GitHubReleaseBranchCommit -Commit $commit -SourceSha ('a' * 40) -Version '1.8.5' -Additions $changes))
{
    throw 'Expected to resume the exact existing App-signed commit.'
}

$commit.files[0].sha = 'b' * 40
if (Test-GitHubReleaseBranchCommit -Commit $commit -SourceSha ('a' * 40) -Version '1.8.5' -Additions $changes)
{
    throw 'A conflicting branch commit must not be resumed.'
}

function Invoke-GitHubReleaseWriteApi
{
    param([string] $Path, [System.Collections.IDictionary] $Body, [switch] $Paginate)

    if ($null -ne $Body)
    {
        if ($null -ne $createdPull)
        {
            switch -Wildcard ($Path)
            {
                '*/git/refs'
                {
                    if ($Body.ref -cne 'refs/heads/release/v1.8.5' -or $Body.sha -cne ('a' * 40))
                    {
                        throw 'Expected to create the branch at the authenticated source SHA.'
                    }

                    return @{ ref = $Body.ref; object = @{ sha = $Body.sha } }
                }
                'graphql'
                {
                    if ($Body.variables.input.expectedHeadOid -cne ('a' * 40) -or
                        $Body.variables.input.fileChanges.additions.Count -ne 10)
                    {
                        throw 'The signed commit must bind the expected branch head and all validated files.'
                    }

                    return @{ data = @{ createCommitOnBranch = @{ commit = @{ oid = 'c' * 40 } } } }
                }
                '*/pulls'
                {
                    if ($Body.base -cne 'main' -or $Body.head -cne 'release/v1.8.5')
                    {
                        throw 'Expected to create the release PR against main.'
                    }

                    return $createdPull
                }
                '*/issues/123/labels'
                {
                    if ($Body.labels.Count -ne 1 -or $Body.labels[0] -cne 'release')
                    {
                        throw 'Expected to apply the release label.'
                    }

                    $createdPull.labels = @(@{ name = 'release' })
                    return $createdPull.labels
                }
                '*/dispatches'
                {
                    if ($Body.event_type -cne 'pr-metrics-release-pr-ready' -or
                        $Body.client_payload.pullRequestNumber -ne 123L -or
                        $Body.client_payload.expectedHeadSha -cne $createdPull.head.sha)
                    {
                        throw 'Expected to notify GitHub of the verified release PR and head.'
                    }

                    $script:pinEvent = $Body
                    return
                }
            }
        }

        throw "Unexpected GitHub write at '$Path'."
    }

    switch -Wildcard ($Path)
    {
        '*/actions/workflows/update-ci-dependencies.lock.yml/runs?event=repository_dispatch*'
        {
            if (-not $Paginate)
            {
                throw 'Refresh reconciliation must enumerate the matching workflow runs.'
            }

            return @{ workflow_runs = $script:refreshRuns }
        }
        '*/contents/*' { return @{ encoding = 'base64'; content = 'eyJtYWpvciI6MSwibWlub3IiOjgsInBhdGNoIjo1fQ==' } }
        '*/pulls?state=*' { return $existingPull }
        '*/pulls/123' { return $createdPull }
        '*/pulls/123/commits?per_page=1' { return @{ sha = 'c' * 40 } }
        "*/commits/$('c' * 40)" { return $releaseCommit }
        '*/git/matching-refs/*' { return $branchRef }
        '*/git/ref/heads/main' { return @{ object = @{ sha = $mainSha } } }
        default { throw "Unexpected GitHub read at '$Path'." }
    }
}

$archivePath = [IO.Path]::GetTempFileName()
$existingPull = $null
$releaseCommit = $null
$createdPull = $null
$mainSha = 'b' * 40
$branchRef = @{ ref = 'refs/heads/release/v1.8.5'; object = @{ sha = 'a' * 40 } }
try
{
    Read-TestReleaseArchive -Files $files -ArchivePath $archivePath
    $digest = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    try
    {
        $null = Invoke-GitHubReleasePrWrite -SourceSha ('a' * 40) -ArtifactSha256 $digest -ArchivePath $archivePath
        throw 'Expected to reject a stale release even when its branch already exists.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The release request is stale: main has advanced.')
        {
            throw
        }
    }

    $releaseCommit = @{
        author = $commit.author
        parents = $commit.parents
        commit = $commit.commit
        files = @(foreach ($addition in $result)
        {
            $content = [Convert]::FromBase64String($addition.contents)
            $blob = [Text.Encoding]::ASCII.GetBytes("blob $($content.Length)`0") + $content
            @{
                filename = $addition.path
                status = if ($addition.path -ceq '.github/release-publish-trigger.txt') { 'added' } else { 'modified' }
                sha = [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]] $blob)).ToLowerInvariant()
            }
        })
    }
    $existingPull = @{
        number = 123L
        user = @{ id = 288118622L }
        state = 'open'
        merged_at = $null
        head = @{ sha = 'd' * 40; ref = 'release/v1.8.5'; repo = @{ id = 309438703L } }
        base = @{ ref = 'main'; repo = @{ id = 309438703L } }
        labels = @(@{ name = 'release' })
    }
    foreach ($state in @('open', 'closed'))
    {
        $existingPull.state = $state
        if ($state -ceq 'closed')
        {
            $existingPull.merged_at = [DateTimeOffset]::UtcNow
        }

        if ((Invoke-GitHubReleasePrWrite -SourceSha ('a' * 40) -ArtifactSha256 $digest -ArchivePath $archivePath) -ne 123L)
        {
            throw 'A matching labeled release with later commits must retain its PR number on retry.'
        }
    }

    $createdPull = $existingPull.Clone()
    $createdPull.head = $existingPull.head.Clone()
    $createdPull.head.sha = 'c' * 40
    $createdPull.state = 'open'
    $createdPull.merged_at = $null
    $createdPull.labels = @()
    $existingPull = $null
    $branchRef = $null
    $mainSha = 'a' * 40
    if ((Invoke-GitHubReleasePrWrite -SourceSha ('a' * 40) -ArtifactSha256 $digest -ArchivePath $archivePath) -ne 123L -or
        $createdPull.labels.Count -ne 1 -or $createdPull.labels[0].name -cne 'release')
    {
        throw 'A new release must create and label the pull request.'
    }

    $script:pinEvent = $null
    Send-GitHubReleasePinRequest -PullRequestNumber 123
    if ($null -eq $script:pinEvent -or $script:pinEvent.client_payload.ContainsKey('refreshNumber'))
    {
        throw 'A confirmed release PR must start the GitHub pin updater.'
    }

    $script:pinEvent = $null
    $createdPull.head.sha = 'd' * 40
    $script:refreshRuns = @()
    $refresh = @{ PullRequestNumber = 123; StaleHeadSha = 'c' * 40; RefreshNumber = 0; SourceRunId = 150; SourceRunAttempt = 2 }
    Send-GitHubReleasePinRequest @refresh
    if ($null -eq $script:pinEvent -or $script:pinEvent.client_payload.refreshNumber -ne 1 -or
        $script:pinEvent.client_payload.expectedHeadSha -cne ('d' * 40) -or $script:pinEvent.client_payload.refreshOf -cne '150-2')
    {
        throw 'A stale proposal must request one refresh for the current release head.'
    }

    $script:refreshRuns = @(@{
        display_title = 'Update CI Dependencies (Office refresh 150-2)'; event = 'repository_dispatch'; head_branch = 'main'
        repository = @{ id = 309438703L }; head_repository = @{ id = 309438703L }; actor = @{ id = 288118622L; type = 'Bot' }
        path = '.github/workflows/update-ci-dependencies.lock.yml'; status = 'queued'
    })
    $script:pinEvent = $null
    Send-GitHubReleasePinRequest @refresh
    if ($null -ne $script:pinEvent)
    {
        throw 'A previously accepted refresh request must not be sent again when Office retries.'
    }

    $script:pinEvent = $null
    try
    {
        $refresh.RefreshNumber = 1
        Send-GitHubReleasePinRequest @refresh
        throw 'Expected to reject a second automatic refresh.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The CI pin target moved again after its automatic refresh.')
        {
            throw
        }
    }

    if ($null -ne $script:pinEvent)
    {
        throw 'An exhausted refresh must not dispatch another request.'
    }

    try
    {
        $refresh.RefreshNumber = 0
        $refresh.StaleHeadSha = 'd' * 40
        Send-GitHubReleasePinRequest @refresh
        throw 'Expected to reject a refresh when the proposal head is current.'
    }
    catch
    {
        if ($_.Exception.Message -cne 'The CI pin target no longer differs from the stale proposal.')
        {
            throw
        }
    }

    $script:pinEvent = $null
    $createdPull.state = 'closed'
    $createdPull.merged_at = [DateTimeOffset]::UtcNow
    Send-GitHubReleasePinRequest -PullRequestNumber 123
    if ($null -ne $script:pinEvent)
    {
        throw 'A merged release must not queue a pin updater.'
    }
}
finally
{
    [IO.File]::Delete($archivePath)
}

Write-Output -InputObject 'GitHub release archive tests passed.'
