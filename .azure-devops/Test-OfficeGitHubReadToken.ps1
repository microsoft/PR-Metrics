# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($env:GH_TOKEN) -or $env:GH_TOKEN.StartsWith('$('))
{
    throw 'The signing canary did not receive the GitHub App token.'
}

$id = gh api --hostname github.com repos/microsoft/PR-Metrics/contents/.github/release-version.json --jq '.type'
if ($LASTEXITCODE -ne 0 -or $id -cne 'file')
{
    throw 'The Office signing identity did not produce a usable repository read token.'
}
