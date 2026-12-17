# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($env:RELEASE_ARTIFACT_ID -cnotmatch '^[1-9][0-9]*\z')
{
    throw 'Expected one release artifact ID from the build job.'
}

$version = Get-Content -LiteralPath '.github/release-publish-trigger.txt'
"VERSION=v$version" >> $env:GITHUB_OUTPUT
