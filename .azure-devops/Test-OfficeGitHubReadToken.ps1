# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($env:GH_TOKEN) -or $env:GH_TOKEN.StartsWith('$('))
{
    throw 'The signing canary did not receive the GitHub App token.'
}

$id = gh api --hostname github.com 'installation/repositories?per_page=100' --paginate --jq '.repositories[] | select(.id == 309438703) | .id'
if ($LASTEXITCODE -ne 0 -or $id -cne '309438703')
{
    throw 'The Office signing identity did not produce a usable repository read token.'
}
