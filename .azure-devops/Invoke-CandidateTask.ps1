# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Use the agent's task runtime, not the Node version on PATH.
if (-not $env:PRMETRICSTASKNODE)
{
    throw 'The installed task did not complete the expected PR updates.'
}

$task = Get-Content -LiteralPath './release/task/task.json' -Raw | ConvertFrom-Json
$target = Join-Path -Path './release/task' -ChildPath $task.execution.Node24.target

# Set the input after the PowerShell task clears INPUT_* variables.
$env:INPUT_FILEMATCHINGPATTERNS = $env:PR_METRICS_FILE_MATCHING_PATTERNS
& $env:PRMETRICSTASKNODE --import './scripts/integration/github.mjs' $target
