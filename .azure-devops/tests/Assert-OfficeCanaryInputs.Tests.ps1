# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..\Assert-OfficeCanaryInputs.ps1'
$cases = @(
    @{ Repository = 'other/PR-Metrics'; Artifact = '0'; Run = '0'; Error = 'Run this canary from microsoft/PR-Metrics.' }
    @{
        Repository = 'microsoft/PR-Metrics'
        Artifact = '0123'
        Run = '456'
        Error = 'Use 0 or a positive artifact ID with at most 18 digits and no leading zeros.'
    }
    @{
        Repository = 'microsoft/PR-Metrics'
        Artifact = '123'
        Run = 'invalid'
        Error = 'Use 0 or a positive run ID with at most 18 digits and no leading zeros.'
    }
    @{
        Repository = 'microsoft/PR-Metrics'
        Artifact = '0'
        Run = '456'
        Error = 'Use both artifact and run IDs for an Actions read check, or omit both for a signing check.'
    }
)

foreach ($case in $cases)
{
    $env:BUILD_REPOSITORY_NAME = $case.Repository
    $env:CANARY_ARTIFACT_ID = $case.Artifact
    $env:CANARY_RUN_ID = $case.Run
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

$env:CANARY_RUN_ID = '0'
if (& $scriptPath)
{
    throw 'Signing mode must not enable artifact verification.'
}

$env:CANARY_ARTIFACT_ID = '123'
$env:CANARY_RUN_ID = '456'
if ((& $scriptPath) -cne '##vso[task.setvariable variable=verifyArtifact;isReadOnly=true]true')
{
    throw 'Valid artifact and run IDs must enable artifact verification.'
}
