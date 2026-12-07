# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

param([switch] $RunCanary)

Set-StrictMode -Version Latest

. (Join-Path -Path $PSScriptRoot -ChildPath 'GitHubAppWriteProducer.ps1')

$script:officeGitHubWorkRecordTag = 'github-actions-work-record'

function Get-OfficeAutomationBuildPage
{
    param([string] $Query)

    $base = 'https://dev.azure.com/office/e853b87d-318c-4879-bedc-5855f3483b54/_apis/build/builds'
    $responseHeaders = @{}
    $page = Invoke-RestMethod -Uri "$base$Query" -Headers @{ Authorization = "Bearer $env:SYSTEM_ACCESSTOKEN" } `
        -MaximumRedirection 0 -TimeoutSec 30 -ResponseHeadersVariable 'responseHeaders'
    return [pscustomobject]@{
        Builds = $page.value
        Next = $responseHeaders['x-ms-continuationtoken'] | Select-Object -First 1
    }
}

function Get-OfficeProcessedGitHubRun
{
    param([Parameter(Mandatory)] [DateTimeOffset] $After, [switch] $IncludeRetries)

    $definition = $env:SYSTEM_DEFINITIONID
    if ($definition -cnotmatch '\A[1-9][0-9]{0,17}\z' -or
        [string]::IsNullOrWhiteSpace($env:SYSTEM_ACCESSTOKEN) -or $env:SYSTEM_ACCESSTOKEN.StartsWith('$('))
    {
        throw 'A protected Office definition and its job token are required to read completed work.'
    }

    $minimum = [uri]::EscapeDataString($After.UtcDateTime.ToString('o', [cultureinfo]::InvariantCulture))
    $query = "?definitions=$definition&minTime=$minimum&queryOrder=finishTimeDescending&statusFilter=completed&tagFilters=$script:officeGitHubWorkRecordTag&`$top=100&api-version=7.1"
    $continuation = ''
    $pages = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    do
    {
        $page = Get-OfficeAutomationBuildPage -Query "$query$continuation"
        foreach ($build in $page.Builds)
        {
            foreach ($tag in $build.tags)
            {
                if ($tag -cmatch '\A(pr-automation|ci-pins|github-release)-[1-9][0-9]*-[1-9][0-9]*\z' -or
                    ($IncludeRetries -and $tag -cmatch '\Aretry-(pr-automation|ci-pins)-[1-9][0-9]*-[1-9][0-9]*\z'))
                {
                    $tag
                }
            }
        }

        $next = $page.Next
        if ($next -and -not $pages.Add($next))
        {
            throw 'Azure DevOps repeated a build history continuation token.'
        }

        $continuation = if ($next) { '&continuationToken=' + [uri]::EscapeDataString($next) } else { '' }
    } while ($continuation)
}

function Get-OfficeAutomationBuildTagsUri
{
    $build = 0
    if ($env:BUILD_SOURCEBRANCH -cne 'refs/heads/main' -or
        $env:BUILD_REPOSITORY_NAME -cne 'microsoft/PR-Metrics' -or
        $env:SYSTEM_DEFINITIONID -cnotmatch '\A[1-9][0-9]{0,17}\z' -or
        -not [int]::TryParse($env:BUILD_BUILDID, [Globalization.NumberStyles]::None, [cultureinfo]::InvariantCulture, [ref] $build) -or
        $build -le 0 -or [string]::IsNullOrWhiteSpace($env:SYSTEM_ACCESSTOKEN) -or $env:SYSTEM_ACCESSTOKEN.StartsWith('$('))
    {
        throw 'A protected Office run and its job token are required to record completed work.'
    }

    return "https://dev.azure.com/office/e853b87d-318c-4879-bedc-5855f3483b54/_apis/build/builds/$build/tags?api-version=7.1"
}

function Add-OfficeAutomationBuildTagSet
{
    param([string] $Uri, [string[]] $Tags)

    $body = ConvertTo-Json -InputObject $Tags -Compress
    $response = Invoke-RestMethod -Uri $Uri -Method Post `
        -Headers @{ Authorization = "Bearer $env:SYSTEM_ACCESSTOKEN" } -MaximumRedirection 0 -TimeoutSec 30 `
        -Body $body -ContentType 'application/json'
    $confirmed = if ($response -is [array]) { $response } else { $response.value }
    foreach ($tag in $Tags)
    {
        if ($tag -cnotin $confirmed)
        {
            throw "Office did not confirm the requested build tag '$tag'."
        }
    }
}

function Add-OfficeProcessedGitHubRun
{
    param
    (
        [Parameter(Mandatory)] [ValidateSet('pr-automation', 'ci-pins', 'github-release', IgnoreCase = $false)] [string] $Operation,
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
        [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunAttempt,
        [switch] $Retry
    )

    if ($Retry -and $Operation -cnotin @('pr-automation', 'ci-pins'))
    {
        throw 'Retry markers are available only for PR automation and CI pins.'
    }

    $tag = if ($Retry) { "retry-$Operation-$RunId-$RunAttempt" } else { "$Operation-$RunId-$RunAttempt" }
    Add-OfficeAutomationBuildTagSet -Uri (Get-OfficeAutomationBuildTagsUri) -Tags @($script:officeGitHubWorkRecordTag, $tag)
}

function Invoke-OfficeWorkRecordCanary
{
    $uri = Get-OfficeAutomationBuildTagsUri
    $index = 'github-actions-work-record-canary'
    $first = 'github-actions-attempt-canary-1'
    $second = 'github-actions-attempt-canary-2'
    foreach ($sample in @($first, $second, $first))
    {
        Add-OfficeAutomationBuildTagSet -Uri $uri -Tags @($index, $sample)
    }

    $response = Invoke-RestMethod -Uri $uri -Method Get `
        -Headers @{ Authorization = "Bearer $env:SYSTEM_ACCESSTOKEN" } -MaximumRedirection 0 -TimeoutSec 30
    $tags = @(if ($response -is [array]) { $response } else { $response.value })
    foreach ($sample in @($index, $first, $second))
    {
        if (($tags -ceq $sample).Count -ne 1)
        {
            throw "Office did not retain exactly one commissioning tag '$sample'."
        }
    }
}

function Get-GitHubRunWindow
{
    param([string] $Workflow, [DateTimeOffset] $Start, [DateTimeOffset] $End)

    $from = $Start.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture)
    $until = $End.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture)
    $path = "repos/microsoft/PR-Metrics/actions/workflows/$Workflow/runs?status=completed&created=$from..$until&per_page=100"
    $first = Get-GitHubProducerApi -Path $path
    if ($null -eq $first)
    {
        throw 'GitHub did not return the completed run list.'
    }

    if ($first['total_count'] -ge 1000)
    {
        $seconds = [long] [Math]::Floor(($End - $Start).TotalSeconds / 2)
        if ($seconds -lt 1)
        {
            throw 'The GitHub run search exceeds its limit within one second.'
        }

        $middle = $Start.AddSeconds($seconds)
        Get-GitHubRunWindow -Workflow $Workflow -Start $Start -End $middle
        Get-GitHubRunWindow -Workflow $Workflow -Start $middle -End $End
        return
    }

    $first['workflow_runs']
    if ($first['total_count'] -gt 100)
    {
        foreach ($page in (Get-GitHubProducerApi -Path "$path&page=2" -Paginate))
        {
            $page['workflow_runs']
        }
    }
}

function Find-GitHubCompletedRun
{
    param
    (
        [ValidateSet('pr-automation', 'ci-pins', 'github-release', IgnoreCase = $false)]
        [string] $Operation,
        [DateTimeOffset] $After,
        [string[]] $Processed
    )

    $target = Get-GitHubAutomationWorkflow -Operation $Operation
    $runs = @(Get-GitHubRunWindow -Workflow $target.file -Start $After.AddDays(-30) -End ([DateTimeOffset]::UtcNow))
    Select-GitHubCompletedRun -Operation $Operation -Runs $runs -After $After -Processed $Processed
}

function Select-GitHubCompletedRun
{
    param
    (
        [ValidateSet('pr-automation', 'ci-pins', 'github-release', IgnoreCase = $false)]
        [string] $Operation,
        [System.Collections.IDictionary[]] $Runs,
        [DateTimeOffset] $After,
        [string[]] $Processed
    )

    $target = Get-GitHubAutomationWorkflow -Operation $Operation
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($key in $Processed)
    {
        [void] $seen.Add($key)
    }

    foreach ($run in $Runs)
    {
        if ($run['status'] -cne 'completed' -or $run['event'] -cnotin $target.events)
        {
            continue
        }

        if ($Operation -ceq 'pr-automation' -and
            ($run['repository'] -isnot [System.Collections.IDictionary] -or $run['repository']['id'] -ne 309438703L -or
                $run['head_repository'] -isnot [System.Collections.IDictionary] -or $run['head_repository']['id'] -ne 309438703L))
        {
            continue
        }

        if ($run['id'] -isnot [long] -or $run['id'] -le 0 -or
            $run['run_attempt'] -isnot [long] -or $run['run_attempt'] -le 0 -or [string]::IsNullOrWhiteSpace($run['conclusion']))
        {
            throw 'GitHub returned an invalid completed run attempt.'
        }

        $updated = if ($run['updated_at'] -is [DateTimeOffset] -or $run['updated_at'] -is [DateTime])
        {
            [DateTimeOffset] $run['updated_at']
        }
        else
        {
            [DateTimeOffset]::Parse($run['updated_at'], [cultureinfo]::InvariantCulture)
        }

        $id = $run['id']
        $attempt = $run['run_attempt']
        $key = "$Operation-$id-$attempt"
        if ($updated -ge $After -and $seen.Add($key))
        {
            [pscustomobject]@{
                Operation = $Operation
                RunId = $id
                RunAttempt = $attempt
                Conclusion = $run['conclusion']
                HeadBranch = $run['head_branch']
                Event = $run['event']
                Key = $key
            }
        }
    }
}

function Select-OfficeGitHubAttempt
{
    param([object[]] $Runs, [string[]] $RetryTags, [ValidateRange(1, 100)] [int] $Limit = 1)

    $retries = @{}
    foreach ($tag in $RetryTags)
    {
        if ($tag -cmatch '\Aretry-((?:pr-automation|ci-pins)-[1-9][0-9]*-[1-9][0-9]*)\z')
        {
            $retries[$Matches[1]] = 1 + [int] $retries[$Matches[1]]
        }
    }

    return $Runs | Sort-Object -Property @{ Expression = { [int] $retries[$_.Key] } }, RunId, RunAttempt | Select-Object -First $Limit
}

function ConvertTo-OfficeGitHubRunMatrix
{
    param
    (
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Runs,
        [Parameter(Mandatory)] [ValidateRange(1, 100)] [int] $Limit
    )

    $matrix = [ordered]@{}
    foreach ($run in ($Runs | Sort-Object -Property RunId, RunAttempt | Select-Object -First $Limit))
    {
        $matrix["Run_$($run.RunId)_$($run.RunAttempt)"] = @{
            runId = $run.RunId.ToString([cultureinfo]::InvariantCulture)
            runAttempt = $run.RunAttempt.ToString([cultureinfo]::InvariantCulture)
            conclusion = $run.Conclusion
        }
    }

    if ($matrix.Count -eq 0)
    {
        $matrix['NoWork'] = @{ runId = '0'; runAttempt = '0'; conclusion = 'skipped' }
    }

    return $matrix
}

if ($RunCanary)
{
    $ErrorActionPreference = 'Stop'
    Invoke-OfficeWorkRecordCanary
}
