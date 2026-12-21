# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

Write-Output -InputObject 'Azure login succeeded. Requesting the Azure DevOps identity profile.'
$profileId = az rest --method get `
    --url 'https://app.vssps.visualstudio.com/_apis/profile/profiles/me?api-version=7.1' `
    --resource '499b84ac-1321-427f-aa17-267ca6975798' `
    --query id --output tsv --only-show-errors
if ($LASTEXITCODE -ne 0)
{
    throw "Azure DevOps profile request failed with exit code $LASTEXITCODE."
}

$parsedId = [guid]::Empty
if ($profileId -isnot [string] -or -not [guid]::TryParseExact($profileId, 'D', [ref]$parsedId) -or $parsedId -eq [guid]::Empty)
{
    throw 'Azure DevOps did not return a valid profile ID.'
}

Write-Output -InputObject "Azure DevOps profile ID: $parsedId"
