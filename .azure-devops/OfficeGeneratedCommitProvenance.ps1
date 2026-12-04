# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

function Test-OfficeGeneratedCommitProvenance
{
    param
    (
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $DefinitionId,
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $BuildId,
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $PullRequestNumber,
        [Parameter(Mandatory)] [string] $ParentSha,
        [Parameter(Mandatory)] [string] $GeneratedSha,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Build,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary[]] $Timeline,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Artifact,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Record,
        [switch] $AllowIneligible,
        [switch] $Intent,
        [string] $TreeSha
    )

    $shaPattern = '\A[0-9a-f]{40}\z'
    $name = if ($Intent) { 'pr-metrics-generated-intent' } else { "pr-metrics-generated-$GeneratedSha" }
    $job = if ($Intent) { 'PrepareChanges' } else { 'GenerateChanges' }
    $schema = if ($Intent) { 3 } else { 2 }
    $matchesResult = if ($Intent)
    {
        $TreeSha -cmatch $shaPattern -and $Record['treeSha'] -ceq $TreeSha
    }
    else
    {
        $Record['generatedSha'] -ceq $GeneratedSha
    }

    if ($ParentSha -cnotmatch $shaPattern -or $GeneratedSha -cnotmatch $shaPattern -or
        $Build['id'] -ne $BuildId -or $Build['definition'] -isnot [System.Collections.IDictionary] -or
        $Build['definition']['id'] -ne $DefinitionId -or $Build['sourceBranch'] -cne 'refs/heads/main' -or
        $Build['sourceVersion'] -cnotmatch $shaPattern -or $Build['repository'] -isnot [System.Collections.IDictionary] -or
        $Build['repository']['id'] -cne 'microsoft/PR-Metrics' -or $Build['repository']['type'] -cne 'GitHub' -or
        $Artifact['name'] -cne $name -or $Artifact['resource'] -isnot [System.Collections.IDictionary] -or
        $Artifact['resource']['type'] -ine 'PipelineArtifact')
    {
        return $false
    }

    $jobId = [guid]::Empty
    if (-not [guid]::TryParseExact($Artifact['source'], 'D', [ref] $jobId) -or $jobId -eq [guid]::Empty -or
        $Record['schemaVersion'] -ne $schema -or $Record['repositoryId'] -ne 309438703L -or
        $Record['pullRequestNumber'] -ne $PullRequestNumber -or $Record['parentSha'] -cne $ParentSha -or
        -not $matchesResult -or $Record['officeBuildId'] -ne $BuildId -or
        $Record['officeJobId'] -ine $Artifact['source'] -or $Record['dependabotEligible'] -isnot [bool] -or
        (-not $AllowIneligible -and -not $Record['dependabotEligible']))
    {
        return $false
    }

    $sourceRunId = 0L
    $sourceAttempt = 0
    $officeAttempt = 0
    $style = [Globalization.NumberStyles]::None
    $culture = [cultureinfo]::InvariantCulture
    if (-not [long]::TryParse([string] $Record['sourceRunId'], $style, $culture, [ref] $sourceRunId) -or $sourceRunId -le 0 -or
        -not [int]::TryParse([string] $Record['sourceRunAttempt'], $style, $culture, [ref] $sourceAttempt) -or $sourceAttempt -le 0 -or
        -not [int]::TryParse([string] $Record['officeJobAttempt'], $style, $culture, [ref] $officeAttempt) -or $officeAttempt -le 0)
    {
        return $false
    }

    if ($Intent -and @($Timeline | Where-Object {
                $_['type'] -ceq 'Job' -and $_['identifier'] -ceq 'ProcessPullRequests.GenerateChanges.__default'
            }).Count -ne 1)
    {
        return $false
    }

    $producer = @($Timeline | Where-Object { $_['id'] -ieq $Artifact['source'] })
    return $producer.Count -eq 1 -and $producer[0]['type'] -ceq 'Job' -and
    $producer[0]['identifier'] -ceq "ProcessPullRequests.$job.__default" -and
    $producer[0]['attempt'] -eq $officeAttempt -and $producer[0]['state'] -ceq 'completed' -and $producer[0]['result'] -ceq 'succeeded'
}

function Invoke-OfficeProvenanceApi
{
    param([string] $Path)

    if ([string]::IsNullOrWhiteSpace($env:SYSTEM_ACCESSTOKEN) -or $env:SYSTEM_ACCESSTOKEN.StartsWith('$('))
    {
        throw 'The Office job token is required to read generated commit provenance.'
    }

    $base = 'https://dev.azure.com/office/e853b87d-318c-4879-bedc-5855f3483b54/_apis'
    $response = Invoke-WebRequest -Uri "$base/$Path" -Headers @{ Authorization = "Bearer $env:SYSTEM_ACCESSTOKEN" } `
        -MaximumRedirection 0 -TimeoutSec 30 -SkipHttpErrorCheck -ErrorAction Stop
    if ($response.StatusCode -eq 404)
    {
        Write-Warning 'The Office build or provenance artifact was not found or is no longer available.'
        return
    }

    if ($response.StatusCode -ne 200)
    {
        throw "The Office provenance API returned HTTP $($response.StatusCode)."
    }

    return $response.Content | ConvertFrom-Json -AsHashtable -ErrorAction Stop
}

function Read-OfficeProvenanceRecord
{
    param([uri] $Uri, [string] $ArtifactName)

    if (-not $Uri.IsAbsoluteUri -or $Uri.Scheme -cne 'https' -or -not $Uri.IsDefaultPort -or $Uri.UserInfo -or
        ($Uri.IdnHost -cne 'dev.azure.com' -and $Uri.IdnHost -cne 'vsblob.dev.azure.com' -and
        $Uri.IdnHost -cnotmatch '\A[a-z0-9-]+\.vsblob\.visualstudio\.com\z'))
    {
        throw 'Office returned an unexpected provenance download host.'
    }

    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $client.MaxResponseContentBufferSize = 128KB
    $client.Timeout = [TimeSpan]::FromSeconds(30)
    try
    {
        try
        {
            $bytes = $client.GetByteArrayAsync($Uri).GetAwaiter().GetResult()
        }
        catch [Net.Http.HttpRequestException], [OperationCanceledException]
        {
            throw 'The signed Office provenance download failed.'
        }
    }
    finally
    {
        $client.Dispose()
    }

    $stream = [IO.MemoryStream]::new($bytes, $false)
    try
    {
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read)
        try
        {
            if ($zip.Entries.Count -ne 1 -or $zip.Entries[0].FullName -cnotin @('provenance.json', "$ArtifactName/provenance.json") -or
                $zip.Entries[0].Length -le 0 -or $zip.Entries[0].Length -gt 64KB)
            {
                throw 'Expected a single bounded Office provenance record.'
            }

            $entry = $zip.Entries[0].Open()
            try
            {
                $document = [byte[]]::new([int] $zip.Entries[0].Length)
                $entry.ReadExactly($document)
                if ($entry.ReadByte() -ne -1)
                {
                    throw 'The Office provenance record did not match its ZIP directory length.'
                }

                $encoding = [Text.UTF8Encoding]::new($false, $true)
                return $encoding.GetString($document) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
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
    }
    finally
    {
        $stream.Dispose()
    }
}

function Get-OfficeProvenanceRecord
{
    param([int] $DefinitionId, [int] $BuildId, [string] $Name)

    $download = Invoke-OfficeProvenanceApi -Path "pipelines/$DefinitionId/runs/$BuildId/artifacts?artifactName=$Name&`$expand=signedContent&api-version=7.1"
    if ($null -eq $download -or $download['name'] -cne $Name -or $download['signedContent'] -isnot [System.Collections.IDictionary] -or
        -not $download['signedContent']['url'])
    {
        return
    }

    return Read-OfficeProvenanceRecord -Uri $download['signedContent']['url'] -ArtifactName $Name
}

function Invoke-OfficeProvenanceCanary
{
    param
    (
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $BuildId,
        [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $DefinitionId
    )

    $name = 'office-provenance-canary'
    $base = "build/builds/$BuildId"
    $timeline = Invoke-OfficeProvenanceApi -Path "$base/timeline?api-version=7.1"
    $list = Invoke-OfficeProvenanceApi -Path "$base/artifacts?api-version=7.1"
    if ($null -eq $timeline -or $null -eq $list)
    {
        throw 'Office returned no timeline or artifact metadata for the commissioning run.'
    }

    $producer = @($timeline['records'] | Where-Object {
            $_['type'] -ceq 'Job' -and $_['identifier'] -ceq 'Commissioning.PublishOfficeProofCanary.__default' -and
            $_['state'] -ceq 'completed' -and $_['result'] -ceq 'succeeded'
        })
    $artifact = @($list['value'] | Where-Object { $_['name'] -ceq $name })
    if ($producer.Count -ne 1 -or $artifact.Count -ne 1 -or $artifact[0]['resource']['type'] -ine 'PipelineArtifact' -or
        $artifact[0]['source'] -ine $producer[0]['id'])
    {
        throw 'The native Office canary artifact did not bind to its successful producing job.'
    }

    $record = Get-OfficeProvenanceRecord -DefinitionId $DefinitionId -BuildId $BuildId -Name $name
    if ($record -isnot [System.Collections.IDictionary] -or $record.Count -ne 3 -or $record['schemaVersion'] -ne 1 -or
        $record['officeBuildId'] -ne $BuildId -or $record['officeJobId'] -ine $producer[0]['id'])
    {
        throw 'The signed Office download did not contain the exact commissioning record.'
    }

    Write-Output -InputObject 'Verified the native Office provenance download and producing job.'
}

function Get-OfficeGeneratedCommitProvenance
{
    param([int] $BuildId, [object] $Context, [object] $Commit, [switch] $AllowIneligible)

    $denied = [pscustomobject]@{ Eligible = $false }
    $definition = 0
    if (-not [int]::TryParse($env:SYSTEM_DEFINITIONID, [Globalization.NumberStyles]::None, [cultureinfo]::InvariantCulture, [ref] $definition) -or
        $definition -le 0 -or $BuildId -le 0 -or $Context.Repository.id -ne 309438703L -or
        $Commit.sha -cnotmatch '\A[0-9a-f]{40}\z' -or @($Commit.parents).Count -ne 1)
    {
        return $denied
    }

    $base = "build/builds/$BuildId"
    $build = Invoke-OfficeProvenanceApi -Path "${base}?api-version=7.1"
    if ($null -eq $build -or $build['id'] -ne $BuildId -or $build['definition']['id'] -ne $definition -or
        $build['sourceBranch'] -cne 'refs/heads/main' -or $build['repository']['id'] -cne 'microsoft/PR-Metrics')
    {
        return $denied
    }

    $timeline = Invoke-OfficeProvenanceApi -Path "$base/timeline?api-version=7.1"
    $list = Invoke-OfficeProvenanceApi -Path "$base/artifacts?api-version=7.1"
    if ($null -eq $timeline -or $null -eq $list)
    {
        return $denied
    }

    $name = "pr-metrics-generated-$($Commit.sha)"
    $artifacts = @($list['value'] | Where-Object { $_['name'] -ceq $name })
    $intent = $artifacts.Count -eq 0
    $treeSha = ''
    if ($intent)
    {
        if ($null -eq $Commit.author -or $Commit.author.id -ne 288118622L -or $Commit.author.type -cne 'Bot' -or
            -not $Commit.commit.verification.verified -or $Commit.commit.verification.reason -cne 'valid' -or
            $Commit.commit.message -cnotmatch "\Achore: fix linting, update dist folder\r?\n\r?\nPR-Metrics-Office-Build: $BuildId\z")
        {
            return $denied
        }

        $treeSha = $Commit.commit.tree.sha
        $name = 'pr-metrics-generated-intent'
        $artifacts = @($list['value'] | Where-Object { $_['name'] -ceq $name })
    }

    if ($artifacts.Count -ne 1 -or $artifacts[0]['resource']['type'] -ine 'PipelineArtifact')
    {
        return $denied
    }

    $record = Get-OfficeProvenanceRecord -DefinitionId $definition -BuildId $BuildId -Name $name
    if ($record -isnot [System.Collections.IDictionary] -or -not (Test-OfficeGeneratedCommitProvenance -DefinitionId $definition `
                -BuildId $BuildId -PullRequestNumber $Context.PullRequest.number -ParentSha $Commit.parents[0].sha -GeneratedSha $Commit.sha `
                -Build $build -Timeline $timeline['records'] -Artifact $artifacts[0] -Record $record -AllowIneligible:$AllowIneligible `
                -Intent:$intent -TreeSha $treeSha))
    {
        return $denied
    }

    $source = Get-AutomationSource -RunId $record['sourceRunId'] -RunAttempt $record['sourceRunAttempt']
    if (-not $source.Valid -or $source.Repository.id -ne 309438703L -or $source.Run.head_sha -cne $record['parentSha'] -or
        $source.Run.head_branch -cne $Context.Run.head_branch)
    {
        return $denied
    }

    if ($intent)
    {
        $record['generatedSha'] = $Commit.sha
    }

    return [pscustomobject]@{ Eligible = $true; Record = $record }
}

function Get-OfficeRecoveredGeneratedCommit
{
    param([object] $Context)

    $sha = $Context.PullRequest.head.sha
    if (-not (Test-AutomationSha -Value $sha))
    {
        return ''
    }

    $commit = Invoke-GitHubApi -Path "repos/microsoft/PR-Metrics/commits/$sha"
    if ($commit.sha -cne $sha -or $null -eq $commit.author -or $commit.author.id -ne 288118622L -or
        $commit.author.type -cne 'Bot' -or -not $commit.commit.verification.verified -or $commit.commit.verification.reason -cne 'valid' -or
        @($commit.parents).Count -ne 1 -or $commit.parents[0].sha -cne $Context.Run.head_sha -or
        $commit.commit.message -cnotmatch '\Achore: fix linting, update dist folder\r?\n\r?\nPR-Metrics-Office-Build: [1-9][0-9]{0,9}\z')
    {
        return ''
    }

    $proof = Get-GeneratedCommitProvenance -Context $Context -Commit $commit -OfficeProvenanceReader {
        param([int] $BuildId, [object] $Context, [object] $Commit)
        Get-OfficeGeneratedCommitProvenance -BuildId $BuildId -Context $Context -Commit $Commit -AllowIneligible
    }
    if (-not $proof.Eligible)
    {
        throw 'The signed Office commit has no completed verified provenance.'
    }

    if ($proof.Record['sourceRunId'] -eq $Context.Run.id -and
        $proof.Record['sourceRunAttempt'] -eq $Context.Run.run_attempt)
    {
        return $sha
    }

    return ''
}
