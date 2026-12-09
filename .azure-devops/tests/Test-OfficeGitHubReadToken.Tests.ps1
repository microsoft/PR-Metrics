# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..\Test-OfficeGitHubReadToken.ps1'
$fixture = @{ Response = $null; ExitCode = 0 }

function gh
{
    $expected = @(
        'api', '--hostname', 'github.com', 'installation/repositories?per_page=100',
        '--paginate', '--jq', '.repositories[] | select(.id == 309438703) | .id'
    )
    if (($args -join '|') -cne ($expected -join '|'))
    {
        throw 'The canary did not request all installation repositories for the expected repository ID.'
    }

    Set-Variable -Name LASTEXITCODE -Scope 1 -Value $fixture.ExitCode
    return $fixture.Response
}

$env:GH_TOKEN = 'fixture'
$fixture.Response = '309438703'
& $scriptPath

foreach ($case in @(
    @{ Token = 'fixture'; Response = $null; ExitCode = 0; Error = 'The Office signing identity did not produce a usable repository read token.' }
    @{ Token = 'fixture'; Response = '309438703'; ExitCode = 1; Error = 'The Office signing identity did not produce a usable repository read token.' }
    @{ Token = '$(GitHubAppToken)'; Response = $null; ExitCode = 0; Error = 'The signing canary did not receive the GitHub App token.' }
))
{
    $env:GH_TOKEN = $case.Token
    $fixture.Response = $case.Response
    $fixture.ExitCode = $case.ExitCode
    try
    {
        & $scriptPath
        throw "Expected validation to fail: $($case.Error)"
    }
    catch
    {
        if ($_.Exception.Message -cne $case.Error)
        {
            throw
        }
    }
}
