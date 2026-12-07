# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($env:BUILD_REPOSITORY_NAME -cne 'microsoft/PR-Metrics')
{
    throw 'Run this canary from microsoft/PR-Metrics.'
}

$idPattern = '\A(0|[1-9][0-9]{0,17})\z'
if ($env:CANARY_ARTIFACT_ID -cnotmatch $idPattern)
{
    throw 'Use 0 or a positive artifact ID with at most 18 digits and no leading zeros.'
}

if ($env:CANARY_RUN_ID -cnotmatch $idPattern)
{
    throw 'Use 0 or a positive run ID with at most 18 digits and no leading zeros.'
}

if (($env:CANARY_ARTIFACT_ID -ceq '0') -ne ($env:CANARY_RUN_ID -ceq '0'))
{
    throw 'Use both artifact and run IDs for an Actions read check, or omit both for a signing check.'
}

if ($env:CANARY_ARTIFACT_ID -cne '0')
{
    Write-Output -InputObject '##vso[task.setvariable variable=verifyArtifact;isReadOnly=true]true'
}
