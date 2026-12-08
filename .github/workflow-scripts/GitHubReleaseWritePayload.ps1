# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest

function Get-GitHubReleaseWriteFile
{
    return @(
        '.github/release-publish-trigger.txt'
        '.github/release-version.json'
        'README.md'
        'package.json'
        'package-lock.json'
        'src/task/Strings/resources.resjson/en-US/resources.resjson'
        'src/task/src/utilities/constants.ts'
        'src/task/task.json'
        'src/task/task.loc.json'
        'src/vss-extension.json'
    )
}

function New-GitHubReleaseWritePayload
{
    [CmdletBinding(SupportsShouldProcess)]
    param
    (
        [Parameter(Mandatory)]
        [string] $RepositoryDirectory,
        [Parameter(Mandatory)]
        [string] $DestinationDirectory,
        [Parameter(Mandatory)]
        [string] $Version
    )

    if ($Version -cnotmatch '\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z')
    {
        throw 'A stable Major.Minor.Patch release version is required.'
    }

    $current = [version]::Parse($Version)
    if (Test-Path -LiteralPath $DestinationDirectory)
    {
        throw 'The release payload destination must not exist.'
    }

    $inputs = @{}
    foreach ($file in Get-GitHubReleaseWriteFile)
    {
        $path = Join-Path -Path $RepositoryDirectory -ChildPath $file
        $item = Get-Item -LiteralPath $path -ErrorAction Stop
        if ($item -isnot [System.IO.FileInfo] -or ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or
            $item.Length -le 0 -or $item.Length -gt 100MB)
        {
            throw "Release payload file '$file' is not a bounded regular file."
        }

        $inputs[$file] = $item.FullName
    }

    $marker = (Get-Content -LiteralPath $inputs['.github/release-publish-trigger.txt'] -Raw -ErrorAction Stop).Trim()
    if ($marker -cne $Version)
    {
        throw 'The release marker must match the requested version.'
    }

    $next = Get-Content -LiteralPath $inputs['.github/release-version.json'] -Raw -ErrorAction Stop |
        ConvertFrom-Json -AsHashtable -ErrorAction Stop
    if ($next -isnot [System.Collections.IDictionary] -or $next['major'] -isnot [long] -or
        $next['minor'] -isnot [long] -or $next['patch'] -isnot [long] -or
        $next['major'] -ne $current.Major -or $next['minor'] -ne $current.Minor -or $next['patch'] -ne ($current.Build + 1L))
    {
        throw 'The next release version must be one patch ahead.'
    }

    if (-not $PSCmdlet.ShouldProcess($DestinationDirectory, 'Stage release payload files'))
    {
        return
    }

    foreach ($file in Get-GitHubReleaseWriteFile)
    {
        $target = Join-Path -Path $DestinationDirectory -ChildPath $file
        [void] [System.IO.Directory]::CreateDirectory((Split-Path -Path $target -Parent))
        Copy-Item -LiteralPath $inputs[$file] -Destination $target -ErrorAction Stop
    }
}
