# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

function Get-GitHubAutomationWorkflow
{
    param([ValidateSet('pr-automation', 'github-release', 'ci-pins', IgnoreCase = $false)] [string] $Operation)

    switch ($Operation)
    {
        'pr-automation' { @{ file = 'build.yml'; events = @('pull_request') } }
        'github-release' { @{ file = 'release-publish.yml'; job = 'Release'; name = 'github-release'; events = @('push', 'workflow_dispatch') } }
        'ci-pins' { @{ file = 'update-ci-dependencies.lock.yml'; job = 'Export CI Pin Proposal'; name = 'ci-pin-proposal'; events = @('repository_dispatch', 'workflow_dispatch') } }
    }
}

function ConvertTo-GitHubAppWriteProducer
{
    param
    (
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Run,
        [Parameter(Mandatory)]
        [System.Collections.IDictionary] $Job,
        [System.Collections.IDictionary] $Artifact,
        [string] $ExpectedArtifactName,
        [switch] $AllowSkipped
    )

    $repositoryId = 309438703L
    if ($Run['repository'] -isnot [System.Collections.IDictionary] -or
        $Run['head_repository'] -isnot [System.Collections.IDictionary] -or
        $Run['repository']['id'] -ne $repositoryId -or $Run['head_repository']['id'] -ne $repositoryId -or
        $Run['head_branch'] -cne 'main' -or $Run['head_sha'] -cnotmatch '\A[0-9a-f]{40}\z')
    {
        throw 'The producer run does not belong to trusted main.'
    }

    if ($Run['id'] -isnot [long] -or $Run['id'] -le 0 -or $Run['run_attempt'] -isnot [long] -or
        $Run['run_attempt'] -le 0 -or $Run['workflow_id'] -isnot [long] -or $Run['workflow_id'] -le 0 -or
        $Job['id'] -isnot [long] -or $Job['id'] -le 0 -or
        $Job['run_id'] -ne $Run['id'] -or $Job['run_attempt'] -ne $Run['run_attempt'])
    {
        throw 'The producer job does not belong to this GitHub run attempt.'
    }

    if ($Job['status'] -cne 'completed' -or
        ($Job['conclusion'] -cne 'success' -and -not ($AllowSkipped -and $Job['conclusion'] -ceq 'skipped')))
    {
        throw 'The producer job did not complete successfully.'
    }

    $evidence = @{
        repositoryId = $repositoryId
        workflowId   = $Run['workflow_id']
        workflowPath = $Run['path']
        jobId        = $Job['id']
        runId        = $Run['id']
        runAttempt   = $Run['run_attempt']
        workflowSha  = $Run['head_sha']
        jobName      = $Job['name']
        headBranch   = $Run['head_branch']
        event        = $Run['event']
        status       = $Job['status']
        conclusion   = $Job['conclusion']
    }
    if ($null -ne $Artifact -or $ExpectedArtifactName)
    {
        $startedAt = [DateTimeOffset]::MinValue
        $completedAt = [DateTimeOffset]::MinValue
        $createdAt = [DateTimeOffset]::MinValue
        $culture = [cultureinfo]::InvariantCulture
        $style = [System.Globalization.DateTimeStyles]::AssumeUniversal
        if ($null -eq $Artifact -or -not $ExpectedArtifactName -or $Artifact['name'] -cne $ExpectedArtifactName -or
            $Artifact['id'] -isnot [long] -or $Artifact['id'] -le 0 -or
            $Artifact['expired'] -isnot [bool] -or $Artifact['expired'] -or
            $Artifact['digest'] -cnotmatch '\Asha256:[0-9a-f]{64}\z' -or
            $Artifact['workflow_run'] -isnot [System.Collections.IDictionary] -or
            $Artifact['workflow_run']['id'] -ne $Run['id'] -or
            $Artifact['workflow_run']['repository_id'] -ne $repositoryId -or
            $Artifact['workflow_run']['head_repository_id'] -ne $repositoryId -or
            $Artifact['workflow_run']['head_sha'] -cne $Run['head_sha'] -or
            -not [DateTimeOffset]::TryParse(([string] $Job['started_at']), $culture, $style, [ref] $startedAt) -or
            -not [DateTimeOffset]::TryParse(([string] $Job['completed_at']), $culture, $style, [ref] $completedAt) -or
            -not [DateTimeOffset]::TryParse(([string] $Artifact['created_at']), $culture, $style, [ref] $createdAt) -or
            $createdAt -lt $startedAt -or $createdAt -gt $completedAt)
        {
            throw 'The artifact does not belong to the successful producer job.'
        }

        $evidence['artifactId'] = $Artifact['id']
        $evidence['artifactSha256'] = $Artifact['digest'].Substring(7)
    }

    return $evidence
}

function Get-GitHubCompletedProducer
{
    param
    (
        [Parameter(Mandatory)]
        [ValidateSet('github-release', 'ci-pins', IgnoreCase = $false)]
        [string] $Operation,
        [Parameter(Mandatory)]
        [ValidateRange(1, [long]::MaxValue)]
        [long] $RunId,
        [Parameter(Mandatory)]
        [ValidateRange(1, [long]::MaxValue)]
        [long] $RunAttempt,
        [switch] $PinRequest
    )

    $base = 'repos/microsoft/PR-Metrics/actions'
    $target = Get-GitHubAutomationWorkflow -Operation $Operation
    if ($PinRequest -and $Operation -cne 'ci-pins')
    {
        throw 'Only the CI pin workflow produces a request receipt.'
    }

    $workflow = Get-GitHubProducerApi -Path "$base/workflows/$($target.file)"
    $attemptPath = "$base/runs/$RunId/attempts/$RunAttempt"
    $run = Get-GitHubProducerApi -Path $attemptPath
    if ($workflow['path'] -cne ".github/workflows/$($target.file)" -or
        $run['path'] -cne $workflow['path'] -or $run['workflow_id'] -ne $workflow['id'] -or
        $run['id'] -ne $RunId -or $run['run_attempt'] -ne $RunAttempt -or
        $run['event'] -cnotin $target.events -or
        $run['status'] -cne 'completed' -or
        ($run['conclusion'] -cne 'success' -and -not ($PinRequest -and $run['event'] -ceq 'repository_dispatch' -and
                $run['conclusion'] -ceq 'failure')))
    {
        throw "Expected a successful completed GitHub run for $Operation."
    }

    if ($PinRequest)
    {
        if ($run['event'] -cne 'repository_dispatch')
        {
            return
        }

        $target.job = 'Record CI Pin Request'
        $target.name = 'ci-pin-request'
    }

    $pages = Get-GitHubProducerApi -Path "$attemptPath/jobs?per_page=100" -Paginate
    $jobs = @(foreach ($page in $pages) { $page['jobs'] | Where-Object { $_['name'] -ceq $target.job } })
    if ($jobs.Count -ne 1)
    {
        throw 'Expected one producer job in the specified GitHub run attempt.'
    }

    if ($Operation -ceq 'ci-pins' -and -not $PinRequest -and $jobs[0]['status'] -ceq 'completed' -and $jobs[0]['conclusion'] -ceq 'skipped')
    {
        $null = ConvertTo-GitHubAppWriteProducer -Run $run -Job $jobs[0] -AllowSkipped
        return
    }

    $name = "$($target.name)-$RunAttempt"
    $pages = Get-GitHubProducerApi -Path "$base/runs/$RunId/artifacts?per_page=100&name=$name" -Paginate
    $artifacts = @(foreach ($page in $pages) { $page['artifacts'] | Where-Object { $_['name'] -ceq $name } })
    if ($artifacts.Count -ne 1)
    {
        throw "Expected one $Operation artifact for this GitHub run attempt."
    }

    $producer = ConvertTo-GitHubAppWriteProducer -Run $run -Job $jobs[0] -Artifact $artifacts[0] -ExpectedArtifactName $name
    return [pscustomobject]@{ SourceSha = $producer['workflowSha']; Artifact = $artifacts[0]; Conclusion = $run['conclusion'] }
}

function Get-GitHubProducerApi
{
    param([string] $Path, [switch] $Paginate)

    $options = if ($Paginate) { @('--paginate', '--slurp') } else { @() }
    $json = & gh api --hostname github.com @options $Path
    if ($LASTEXITCODE -ne 0)
    {
        throw "Unable to read GitHub producer metadata from '$Path'."
    }

    return ($json -join "`n") | ConvertFrom-Json -AsHashtable -ErrorAction Stop
}
