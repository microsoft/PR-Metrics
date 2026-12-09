# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

@{
    schemaVersion = 1
    officeBuildId = [int] $env:BUILD_BUILDID
    officeJobId = ([guid] $env:SYSTEM_JOBID).ToString('D')
} | ConvertTo-Json -Compress |
    Set-Content -LiteralPath (Join-Path -Path $env:BUILD_ARTIFACTSTAGINGDIRECTORY -ChildPath 'provenance.json') -Encoding utf8NoBOM
