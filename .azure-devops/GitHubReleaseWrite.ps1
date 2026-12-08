# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '.github', 'workflow-scripts', 'GitHubReleaseWritePayload.ps1')

function Test-GitHubReleaseBranchCommit
{
    param
    (
        [System.Collections.IDictionary] $Commit,
        [string] $SourceSha,
        [string] $Version,
        [System.Collections.IDictionary[]] $Additions
    )

    return Test-GitHubAppBranchCommit -Commit $Commit -SourceSha $SourceSha -Message "feat: release v$Version" -Additions $Additions
}

function Test-GitHubAppBranchCommit
{
    param
    (
        [System.Collections.IDictionary] $Commit,
        [string] $SourceSha,
        [string] $Message,
        [System.Collections.IDictionary[]] $Additions
    )

    if ($Commit['author'] -isnot [System.Collections.IDictionary] -or $Commit['author']['id'] -ne 288118622L -or
        $Commit['commit'] -isnot [System.Collections.IDictionary] -or $Commit['commit']['message'] -cne $Message -or
        $Commit['commit']['verification'] -isnot [System.Collections.IDictionary] -or
        $Commit['commit']['verification']['verified'] -ne $true -or $Commit['commit']['verification']['reason'] -cne 'valid' -or
        @($Commit['parents']).Count -ne 1 -or $Commit['parents'][0]['sha'] -cne $SourceSha -or
        @($Commit['files']).Count -ne $Additions.Count)
    {
        return $false
    }

    foreach ($addition in $Additions)
    {
        $matchingFiles = @($Commit['files'] | Where-Object { $_['filename'] -ceq $addition['path'] })
        if ($matchingFiles.Count -ne 1 -or $matchingFiles[0]['status'] -cnotin @('added', 'modified'))
        {
            return $false
        }

        $bytes = [Convert]::FromBase64String($addition['contents'])
        $header = [System.Text.Encoding]::ASCII.GetBytes("blob $($bytes.Length)`0")
        $sha = [Convert]::ToHexString([System.Security.Cryptography.SHA1]::HashData([byte[]] ($header + $bytes))).ToLowerInvariant()
        if ($matchingFiles[0]['sha'] -cne $sha)
        {
            return $false
        }
    }

    return $true
}

function Invoke-GitHubReleaseWriteApi
{
    param
    (
        [string] $Path,
        [System.Collections.IDictionary] $Body,
        [ValidateSet('POST', 'PATCH')]
        [string] $Method = 'POST',
        [switch] $Paginate
    )

    if ([string]::IsNullOrWhiteSpace($env:GH_TOKEN))
    {
        throw 'A repository-scoped GitHub App token is required for release operations.'
    }

    if ($Paginate)
    {
        $json = & gh api --hostname github.com --paginate --slurp $Path
    }
    elseif ($null -eq $Body)
    {
        $json = & gh api --hostname github.com $Path
    }
    else
    {
        $json = $Body | ConvertTo-Json -Depth 20 -Compress |
            & gh api --hostname github.com --method $Method $Path --input -
    }

    if ($LASTEXITCODE -ne 0)
    {
        throw "The GitHub API rejected the release operation at '$Path'."
    }

    if ($json)
    {
        return ($json -join "`n") | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    }
}

function Invoke-GitHubReleasePrWrite
{
    param
    (
        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $SourceSha,
        [Parameter(Mandatory)]
        [ValidatePattern('\A[0-9a-f]{64}\z')]
        [string] $ArtifactSha256,
        [Parameter(Mandatory)]
        [string] $ArchivePath
    )

    $digest = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    if ($digest -cne $ArtifactSha256)
    {
        throw 'The downloaded release archive does not match the authorised digest.'
    }

    $repository = 'microsoft/PR-Metrics'
    $base = "repos/$repository"
    $versionFile = Invoke-GitHubReleaseWriteApi -Path "$base/contents/.github/release-version.json?ref=$SourceSha"
    if ($versionFile['encoding'] -cne 'base64' -or $versionFile['content'] -isnot [string])
    {
        throw 'GitHub did not return the source release version.'
    }

    $versionData = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($versionFile['content'])) |
        ConvertFrom-Json -AsHashtable -ErrorAction Stop
    $version = '{0}.{1}.{2}' -f $versionData['major'], $versionData['minor'], $versionData['patch']
    $stream = [System.IO.File]::OpenRead($ArchivePath)
    try
    {
        $additions = @(Read-GitHubReleaseWriteArchive -Stream $stream -Version $version)
    }
    finally
    {
        $stream.Dispose()
    }

    $branch = "release/v$version"
    $pulls = @(Invoke-GitHubReleaseWriteApi -Path "$base/pulls?state=all&base=main&head=microsoft:$branch&per_page=100")
    if ($pulls.Count -gt 1)
    {
        throw 'Multiple pull requests already exist for the release branch.'
    }

    $pull = if ($pulls.Count -eq 1) { $pulls[0] } else { $null }
    $existing = $null -ne $pull
    if (-not $existing)
    {
        $main = Invoke-GitHubReleaseWriteApi -Path "$base/git/ref/heads/main"
        if ($main['object']['sha'] -cne $SourceSha)
        {
            throw 'The release request is stale: main has advanced.'
        }

        $refs = @(Invoke-GitHubReleaseWriteApi -Path "$base/git/matching-refs/heads/$branch" |
                Where-Object { $_ -is [System.Collections.IDictionary] -and $_['ref'] -ceq "refs/heads/$branch" })
        $head = $SourceSha
        if ($refs.Count -eq 0)
        {
            $ref = Invoke-GitHubReleaseWriteApi -Path "$base/git/refs" -Body @{ ref = "refs/heads/$branch"; sha = $SourceSha }
            if ($ref['ref'] -cne "refs/heads/$branch" -or $ref['object']['sha'] -cne $SourceSha)
            {
                throw 'GitHub returned an unexpected release branch.'
            }
        }
        elseif ($refs.Count -eq 1 -and $refs[0]['object']['sha'] -cmatch '\A[0-9a-f]{40}\z')
        {
            $head = $refs[0]['object']['sha']
        }
        else
        {
            throw 'GitHub returned ambiguous or invalid release branches.'
        }

        if ($head -ceq $SourceSha)
        {
            $response = Invoke-GitHubReleaseWriteApi -Path 'graphql' -Body @{
                query = 'mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }'
                variables = @{
                    input = @{
                        branch = @{ repositoryNameWithOwner = $repository; branchName = $branch }
                        expectedHeadOid = $SourceSha
                        message = @{ headline = "feat: release v$version" }
                        fileChanges = @{ additions = $additions }
                    }
                }
            }
            if ($response.Contains('errors') -or $response['data']['createCommitOnBranch']['commit']['oid'] -cnotmatch '\A[0-9a-f]{40}\z')
            {
                throw 'GitHub did not confirm the signed release commit.'
            }

            $head = $response['data']['createCommitOnBranch']['commit']['oid']
        }

        $commit = Invoke-GitHubReleaseWriteApi -Path "$base/commits/$head"
        if (-not (Test-GitHubReleaseBranchCommit -Commit $commit -SourceSha $SourceSha -Version $version -Additions $additions))
        {
            throw 'The existing release commit is not the expected signed change.'
        }

        $pull = Invoke-GitHubReleaseWriteApi -Path "$base/pulls" -Body @{
            base  = 'main'
            head  = $branch
            title = "[Autogenerated] Release v$version with Package Updates"
            body  = "Autogenerated release for PR Metrics v$version. This includes version updates and dependency updates."
        }
        if ($pull['head']['sha'] -cne $head)
        {
            throw 'The release branch changed while GitHub created the pull request.'
        }
    }

    if ($pull['number'] -isnot [long] -or $pull['number'] -le 0 -or
        $pull['user']['id'] -ne 288118622L -or $pull['head']['repo']['id'] -ne 309438703L -or
        $pull['base']['repo']['id'] -ne 309438703L -or $pull['head']['ref'] -cne $branch -or
        $pull['base']['ref'] -cne 'main' -or $pull['head']['sha'] -cnotmatch '\A[0-9a-f]{40}\z' -or
        ($pull['state'] -cne 'open' -and (-not $existing -or $pull['state'] -cne 'closed' -or $null -eq $pull['merged_at'])))
    {
        throw 'GitHub returned a pull request that conflicts with the release request.'
    }

    $number = $pull['number']
    if ($existing)
    {
        $firstCommit = @(Invoke-GitHubReleaseWriteApi -Path "$base/pulls/$number/commits?per_page=1")
        if ($firstCommit.Count -ne 1 -or $firstCommit[0]['sha'] -cnotmatch '\A[0-9a-f]{40}\z')
        {
            throw 'GitHub did not return the first release pull request commit.'
        }

        $commit = Invoke-GitHubReleaseWriteApi -Path "$base/commits/$($firstCommit[0]['sha'])"
        if (-not (Test-GitHubReleaseBranchCommit -Commit $commit -SourceSha $SourceSha -Version $version -Additions $additions))
        {
            throw 'An existing release pull request conflicts with this request.'
        }
    }

    $labels = @($pull['labels'] | ForEach-Object { $_['name'] })
    if ('release' -cnotin $labels)
    {
        if ($pull['state'] -cne 'open')
        {
            throw 'The merged release pull request has no release label.'
        }

        $applied = @(Invoke-GitHubReleaseWriteApi -Path "$base/issues/$number/labels" -Body @{ labels = @('release') })
        if ('release' -cnotin @($applied | ForEach-Object { $_['name'] }))
        {
            throw 'GitHub did not confirm the release label.'
        }
    }

    return $number
}

function Send-GitHubReleasePinRequest
{
    [CmdletBinding(DefaultParameterSetName = 'Initial')]
    param
    (
        [Parameter(Mandatory)]
        [ValidateRange(1, [long]::MaxValue)]
        [long] $PullRequestNumber,
        [Parameter(Mandatory, ParameterSetName = 'Refresh')]
        [ValidatePattern('\A[0-9a-f]{40}\z')]
        [string] $StaleHeadSha,
        [Parameter(Mandatory, ParameterSetName = 'Refresh')]
        [ValidateRange(0, 1)]
        [long] $RefreshNumber,
        [Parameter(Mandatory, ParameterSetName = 'Refresh')]
        [ValidateRange(1, [long]::MaxValue)]
        [long] $SourceRunId,
        [Parameter(Mandatory, ParameterSetName = 'Refresh')]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $SourceRunAttempt
    )

    $base = 'repos/microsoft/PR-Metrics'
    $pull = Invoke-GitHubReleaseWriteApi -Path "$base/pulls/$PullRequestNumber"
    if ($pull['number'] -ne $PullRequestNumber -or $pull['user']['id'] -ne 288118622L -or
        $pull['base']['repo']['id'] -ne 309438703L -or $pull['head']['repo']['id'] -ne 309438703L -or
        $pull['base']['ref'] -cne 'main' -or $pull['head']['ref'] -cnotmatch '\Arelease/v[0-9]+\.[0-9]+\.[0-9]+\z' -or
        $pull['head']['sha'] -cnotmatch '\A[0-9a-f]{40}\z' -or
        'release' -cnotin @($pull['labels'] | ForEach-Object { $_['name'] }))
    {
        throw 'GitHub did not confirm the labelled release pull request for the CI pin updater.'
    }

    if ($null -ne $pull['merged_at'])
    {
        Write-Output -InputObject "Release PR #$PullRequestNumber is already merged. No CI pin update is needed."
        return
    }

    if ($pull['state'] -cne 'open')
    {
        throw 'The release pull request is not open for CI pin updates.'
    }

    $payload = @{ pullRequestNumber = $PullRequestNumber; expectedHeadSha = $pull['head']['sha'] }
    if ($PSCmdlet.ParameterSetName -ceq 'Refresh')
    {
        if ($RefreshNumber -ne 0)
        {
            throw 'The CI pin target moved again after its automatic refresh.'
        }

        if ($payload.expectedHeadSha -ceq $StaleHeadSha)
        {
            throw 'The CI pin target no longer differs from the stale proposal.'
        }

        $refreshOf = "$SourceRunId-$SourceRunAttempt"
        $title = "Update CI Dependencies (Office refresh $refreshOf)"
        $workflow = 'update-ci-dependencies.lock.yml'
        $pages = Invoke-GitHubReleaseWriteApi -Path "$base/actions/workflows/$workflow/runs?event=repository_dispatch&branch=main&per_page=100" -Paginate
        foreach ($page in $pages)
        {
            $matching = @($page['workflow_runs'] | Where-Object {
                    $_['display_title'] -ceq $title -and $_['path'] -ceq ".github/workflows/$workflow" -and
                    $_['event'] -ceq 'repository_dispatch' -and $_['head_branch'] -ceq 'main' -and
                    $_['repository']['id'] -eq 309438703L -and $_['head_repository']['id'] -eq 309438703L -and
                    $_['actor']['id'] -eq 288118622L -and $_['actor']['type'] -ceq 'Bot'
                })
            if ($matching.Count -ne 0)
            {
                Write-Output -InputObject "GitHub has already accepted the CI pin refresh for run $SourceRunId, attempt $SourceRunAttempt."
                return
            }
        }

        $payload.refreshNumber = 1
        $payload.refreshOf = $refreshOf
    }

    $null = Invoke-GitHubReleaseWriteApi -Path "$base/dispatches" -Body @{
        event_type = 'pr-metrics-release-pr-ready'
        client_payload = $payload
    }
}

function Read-GitHubReleaseWriteArchive
{
    param
    (
        [Parameter(Mandatory)]
        [System.IO.Stream] $Stream,
        [Parameter(Mandatory)]
        [string] $Version
    )

    if ($Version -cnotmatch '\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z')
    {
        throw 'A stable Major.Minor.Patch release version is required.'
    }

    $current = [version]::Parse($Version)
    $allowed = @(Get-GitHubReleaseWriteFile)
    $files = [System.Collections.Generic.Dictionary[string, byte[]]]::new([StringComparer]::Ordinal)
    $total = 0L
    $zip = [System.IO.Compression.ZipArchive]::new($Stream, [System.IO.Compression.ZipArchiveMode]::Read, $true)
    try
    {
        if ($zip.Entries.Count -ne $allowed.Count)
        {
            throw 'Release payload entries do not match the permitted files.'
        }

        foreach ($entry in $zip.Entries)
        {
            if ($entry.FullName -cnotin $allowed -or $files.ContainsKey($entry.FullName))
            {
                throw 'Release payload entries do not match the permitted files.'
            }

            $total += $entry.Length
            if ($entry.Length -le 0 -or $total -gt 10MB)
            {
                throw 'Release payload size exceeds the allowed bounds.'
            }

            $source = $entry.Open()
            try
            {
                $bytes = [byte[]]::new($entry.Length)
                $source.ReadExactly($bytes)
                if ($source.ReadByte() -ne -1)
                {
                    throw 'Release payload entry size does not match the ZIP directory.'
                }

                $files.Add($entry.FullName, $bytes)
            }
            finally
            {
                $source.Dispose()
            }
        }
    }
    finally
    {
        $zip.Dispose()
    }

    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    if ($utf8.GetString($files['.github/release-publish-trigger.txt']).Trim() -cne $Version)
    {
        throw 'The release marker must match the requested version.'
    }

    $next = $utf8.GetString($files['.github/release-version.json']) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if ($next -isnot [System.Collections.IDictionary] -or $next['major'] -isnot [long] -or
        $next['minor'] -isnot [long] -or $next['patch'] -isnot [long] -or
        $next['major'] -ne $current.Major -or $next['minor'] -ne $current.Minor -or $next['patch'] -ne ($current.Build + 1L))
    {
        throw 'The next release version must be one patch ahead.'
    }

    foreach ($path in @('package.json', 'package-lock.json', 'src/vss-extension.json', 'src/task/task.json', 'src/task/task.loc.json'))
    {
        $manifest = $utf8.GetString($files[$path]) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        if ($manifest -isnot [System.Collections.IDictionary])
        {
            throw "Release manifests do not all target version $Version."
        }

        $manifestVersion = $manifest['version']
        if ($path -cin @('src/task/task.json', 'src/task/task.loc.json') -and $manifestVersion -is [System.Collections.IDictionary])
        {
            $manifestVersion = '{0}.{1}.{2}' -f $manifestVersion['Major'], $manifestVersion['Minor'], $manifestVersion['Patch']
        }

        if ($manifestVersion -cne $Version -or
            ($path -ceq 'package-lock.json' -and ($manifest['packages'] -isnot [System.Collections.IDictionary] -or
                $manifest['packages'][''] -isnot [System.Collections.IDictionary] -or $manifest['packages']['']['version'] -cne $Version)))
        {
            throw "Release manifests do not all target version $Version."
        }
    }

    foreach ($path in $allowed)
    {
        @{ path = $path; contents = [Convert]::ToBase64String($files[$path]) }
    }
}
