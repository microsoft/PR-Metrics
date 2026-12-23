# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($env:TF_BUILD -ne 'true')
{
    throw 'Marketplace publishing requires Azure Pipelines.'
}

$token = az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken --output tsv --only-show-errors
if ($LASTEXITCODE -ne 0 -or $token -isnot [string] -or $token -notmatch '\A\S+\z')
{
    throw 'Azure CLI did not return a Marketplace access token.'
}

Write-Output -InputObject "##vso[task.setsecret]$token"

# TFX reads --token from process.argv. Read it from stdin to keep it off the OS command line.
$publish = @'
process.argv.push("--token", require("node:fs").readFileSync(0, "utf8").trim());
require("tfx-cli");
'@
$token | node -e $publish tfx extension publish --service-url https://marketplace.visualstudio.com/ --vsix ms-omex.PRMetrics.vsix --no-prompt
