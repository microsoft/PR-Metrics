# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Only promote manifests, never executable files from the dependency job.
foreach ($file in @('package.json', 'package-lock.json'))
{
    Copy-Item -LiteralPath (Join-Path -Path $env:DEPENDENCY_DIRECTORY -ChildPath $file) -Destination $file
}
