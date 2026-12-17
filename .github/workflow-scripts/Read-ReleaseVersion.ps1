# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$release = Get-Content -LiteralPath '.github/release-version.json' -Raw | ConvertFrom-Json
$major = [int]$release.major
$minor = [int]$release.minor
$patch = [int]$release.patch
"major=$major" >> $env:GITHUB_ENV
"minor=$minor" >> $env:GITHUB_ENV
"patch=$patch" >> $env:GITHUB_ENV
"version=$major.$minor.$patch" >> $env:GITHUB_ENV
