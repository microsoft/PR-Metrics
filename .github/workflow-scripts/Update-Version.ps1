# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$release = Get-Content -LiteralPath '.github/release-version.json' -Raw | ConvertFrom-Json
$major = [int]$release.major
$minor = [int]$release.minor
$patch = [int]$release.patch
$version = "$major.$minor.$patch"

function Update-FileContent
{
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [hashtable[]]$Replacements
    )

    $content = Get-Content -Path $Path -Raw
    foreach ($replacement in $Replacements)
    {
        $content = $content -replace $replacement.Pattern, $replacement.Value
    }

    # Remove the trailing newline added by Get-Content -Raw.
    if ($PSCmdlet.ShouldProcess($Path, 'Update file content'))
    {
        Set-Content -Path $Path -Value $content.Substring(0, $content.Length - 1)
    }
}

# Define shared replacement patterns.
$versionPattern = '\d+\.\d+\.\d+'
$versionJsonReplacement = @{ Pattern = "`"version`": `"$versionPattern`""; Value = "`"version`": `"$version`"" }
$friendlyNameReplacement = @{ Pattern = "PR Metrics v$versionPattern"; Value = "PR Metrics v$version" }
$userAgentReplacement = @{ Pattern = "PRMetrics/v$versionPattern"; Value = "PRMetrics/v$version" }
$versionComponentReplacements = @(
    @{ Pattern = '"Major": \d+'; Value = "`"Major`": $major" }
    @{ Pattern = '"Minor": \d+'; Value = "`"Minor`": $minor" }
    @{ Pattern = '"Patch": \d+'; Value = "`"Patch`": $patch" }
)

# GitHub Action reference.
Update-FileContent -Path 'README.md' -Replacements @(
    @{ Pattern = "PR-Metrics@v$versionPattern"; Value = "PR-Metrics@v$version" }
)

# Package and extension manifests.
npm version $version --allow-same-version --no-git-tag-version --ignore-scripts
if ($LASTEXITCODE -ne 0)
{
    throw 'Failed to update package and lockfile versions.'
}

Update-FileContent -Path 'src/vss-extension.json' -Replacements @($versionJsonReplacement)

# Azure DevOps task definitions.
Update-FileContent -Path 'src/task/task.json' -Replacements (@($friendlyNameReplacement) + $versionComponentReplacements)
Update-FileContent -Path 'src/task/task.loc.json' -Replacements $versionComponentReplacements
Update-FileContent -Path 'src/task/Strings/resources.resjson/en-US/resources.resjson' -Replacements @($friendlyNameReplacement)

# Source code user-agent.
Update-FileContent -Path 'src/task/src/utilities/constants.ts' -Replacements @($userAgentReplacement)

# Release version file. The values represent the next release version, so boost
# the patch by 1 beyond the version being released.
$nextPatch = $patch + 1
Update-FileContent -Path '.github/release-version.json' -Replacements @(
    @{ Pattern = '"patch": \d+'; Value = "`"patch`": $nextPatch" }
)

"version=$version" >> $env:GITHUB_ENV
