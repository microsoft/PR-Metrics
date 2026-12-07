# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$coverage = Get-Content -LiteralPath 'debug/task/coverage/coverage-summary.json' -Raw | ConvertFrom-Json
$totals = $coverage.total

@"
## Code Coverage

| Metric     |                       Covered |                       Total |                   Coverage |
|------------|------------------------------:|----------------------------:|---------------------------:|
| Statements | $($totals.statements.covered) | $($totals.statements.total) | $($totals.statements.pct)% |
| Branches   |   $($totals.branches.covered) |   $($totals.branches.total) |   $($totals.branches.pct)% |
| Functions  |  $($totals.functions.covered) |  $($totals.functions.total) |  $($totals.functions.pct)% |
| Lines      |      $($totals.lines.covered) |      $($totals.lines.total) |      $($totals.lines.pct)% |
"@ >> $env:GITHUB_STEP_SUMMARY
