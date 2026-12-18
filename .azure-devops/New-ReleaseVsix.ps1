# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$sources = $env:BUILD_SOURCESDIRECTORY
$tfxDirectory = Join-Path -Path $sources -ChildPath 'node_modules/.bin'
$tfxName = if ($IsWindows) { 'tfx.cmd' } else { 'tfx' }
$tfx = Join-Path -Path $tfxDirectory -ChildPath $tfxName

& $tfx version --no-color
if ($LASTEXITCODE -ne 0)
{
    throw "TFX version check failed with exit code $LASTEXITCODE."
}

Push-Location -LiteralPath (Join-Path -Path $sources -ChildPath 'release')
try
{
    & $tfx extension create --manifest-globs vss-extension.json --output-path ../ms-omex.PRMetrics.vsix
    if ($LASTEXITCODE -ne 0)
    {
        throw "TFX extension creation failed with exit code $LASTEXITCODE."
    }
}
finally
{
    Pop-Location
}

Write-Output -InputObject "##vso[task.setvariable variable=__tfxpath]$tfxDirectory"
