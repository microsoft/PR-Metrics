# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# GitHub attributes PR coverage to the head, not the tested merge commit.
if ($env:PR_HEAD_SHA)
{
    $difference = git diff --name-only $env:PR_HEAD_SHA HEAD --
    if ($LASTEXITCODE -ne 0)
    {
        throw 'Could not compare the PR head with the tested merge commit.'
    }

    if ($difference)
    {
        Write-Warning -Message 'Update the PR branch before uploading coverage: the tested tree differs from the PR head.'
        return
    }
}

$path = (Resolve-Path -LiteralPath 'debug/task/coverage/cobertura-coverage.xml').Path
$settings = [System.Xml.XmlReaderSettings]::new()
$settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
$reader = [System.Xml.XmlReader]::Create($path, $settings)
try
{
    $report = [System.Xml.XmlDocument]::new()
    $report.Load($reader)
}
finally
{
    $reader.Dispose()
}

$report.coverage.sources.source = '.'
foreach ($class in $report.SelectNodes('/coverage/packages/package/classes/class'))
{
    $class.SetAttribute('filename', 'src/task/' + $class.GetAttribute('filename').Replace('\', '/'))
}

$report.Save($path)
'ready=true' >> $env:GITHUB_OUTPUT
