---
# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

name: Update CI Dependencies
run-name: ${{ github.event_name == 'repository_dispatch' && github.event.client_payload.refreshNumber == 1 && format('Update CI Dependencies (Office refresh {0})', github.event.client_payload.refreshOf) || 'Update CI Dependencies' }}

on:
  repository_dispatch:
    types:
      - pr-metrics-release-pr-ready
  bots:
    - microsoft-pr-metrics[bot]
  workflow_dispatch: null

if: >-
  github.ref == 'refs/heads/main' &&
  (github.event_name == 'workflow_dispatch' ||
  (github.event_name == 'repository_dispatch' &&
  github.event.sender.id == 288118622 &&
  github.event.repository.id == 309438703))

permissions:
  actions: read
  contents: read
  copilot-requests: write
  pull-requests: read

concurrency:
  group: update-ci-dependencies
  cancel-in-progress: false

engine:
  id: copilot
  version: "1.0.105"
  checksums-sha256: 1c3c3f505229401c3e56ba9e0a45acef02e563da09e6a857a975d9187fdd46da

network:
  allowed:
    - defaults
    - github
    - learn.microsoft.com

tools:
  edit:
  bash:
    - git *
    - gh api *
    - gh pr list *
    - gh pr view *
    - gh aw compile update-ci-dependencies *
    - gh extension install github/gh-aw *
    - jq *
    - curl *

checkout:
  github-token: ${{ github.token }}
  fetch:
    - "*"
  fetch-depth: 0

steps:
  - name: Install Workflow Maintenance Tools
    run: |
      gh extension install github/gh-aw --pin v1.0.1
    env:
      GH_TOKEN: ${{ github.token }}

safe-outputs:
  push-to-pull-request-branch:
    staged: true
    target: "*"
    required-labels:
      - release
    max: 1
    if-no-changes: ignore
    protected-files: allowed
    allowed-files:
      - .github/workflows/build.yml
      - .github/workflows/pr-automation.yml
      - .github/workflows/release-publish.yml
      - .github/workflows/update-ci-dependencies.md
      - .github/workflows/update-ci-dependencies.lock.yml
      - .github/aw/actions-lock.json
      - .github/actions/mint-github-app-token/action.yml
      - .azure-devops/*.yml
      - package.json
      - .nvmrc
      - docs/dependency-management.md
  noop:
    report-as-issue: false

jobs:
  record_ci_pin_request:
    name: Record CI Pin Request
    runs-on: ubuntu-latest
    if: github.event_name == 'repository_dispatch' && github.event.sender.id == 288118622 && github.repository_id == '309438703'
    permissions:
      contents: read
    steps:
      - name: Checkout the trusted request validator
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          ref: ${{ github.workflow_sha }}
          persist-credentials: false
      - name: Record the authenticated request without agent output
        shell: pwsh
        run: |
          $ErrorActionPreference = 'Stop'
          . ./.github/workflow-scripts/GitHubCiPinProposal.ps1
          $eventPayload = Get-Content -LiteralPath $env:GITHUB_EVENT_PATH -Raw | ConvertFrom-Json -AsHashtable
          Get-GitHubCiPinRequest -EventPayload $eventPayload | ConvertTo-Json -Compress |
              Set-Content -LiteralPath (Join-Path -Path $env:RUNNER_TEMP -ChildPath 'request.json') -Encoding utf8NoBOM
      - name: Upload the authenticated request receipt
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: ci-pin-request-${{ github.run_attempt }}
          path: ${{ runner.temp }}/request.json
          if-no-files-found: error
  export_ci_pins:
    name: Export CI Pin Proposal
    runs-on: ubuntu-latest
    needs: [agent, detection, safe_outputs]
    if: contains(needs.agent.outputs.output_types, 'push_to_pull_request_branch')
    permissions:
      actions: read
      contents: read
      pull-requests: read
    steps:
      - name: Checkout the trusted exporter
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          ref: ${{ github.workflow_sha }}
          persist-credentials: false
      - name: Download agent output and patch
        uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          name: agent
          path: ${{ runner.temp }}/ci-pin-agent
      - name: Bind the clean staged patch to the release PR
        shell: pwsh
        env:
          GH_TOKEN: ${{ github.token }}
          DETECTION_CONCLUSION: ${{ needs.detection.outputs.detection_conclusion }}
          STAGED_RESULT: ${{ needs.safe_outputs.result }}
        run: |
          . ./.github/workflow-scripts/GitHubCiPinProposal.ps1
          Write-GitHubCiPinProposal -AgentDirectory "$env:RUNNER_TEMP/ci-pin-agent" -Destination "$env:RUNNER_TEMP/ci-pin-proposal"
      - name: Upload the proposal
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: ci-pin-proposal-${{ github.run_attempt }}
          path: ${{ runner.temp }}/ci-pin-proposal/
          if-no-files-found: error
---

# Update CI Dependencies

Propose CI dependency pin updates after the Office `PR Metrics – Initiate Release`
pipeline creates the release pull request. Do not create a branch or pull request.
Office applies the proposal after validation.

## Select the Release Pull Request

For `repository_dispatch`, select the pull request named by `pullRequestNumber`
in the event payload. It must still be at `expectedHeadSha`. For a manual run,
use the GitHub CLI to find open pull requests in `$GITHUB_REPOSITORY` that:

- Target `main` and have the `release` label.
- Have their head branch in this repository, not a fork.
- Have a branch matching `release/vX.Y.Z`.
- Have `[Autogenerated] Release v` somewhere in the title. PR Metrics can
  prepend size and coverage indicators, so do not require a title prefix.

For either trigger, the selected pull request must meet all the conditions
above. If there is no unique match, or the requested head changed, make no
changes and report the reason with the `noop` safe output.

Fetch and check out the latest head of that release branch. Use repository files
as data; do not execute scripts, actions, or package lifecycle hooks from the
release branch.

## Scope

Edit only these files:

- `.github/workflows/build.yml`
- `.github/workflows/pr-automation.yml`
- `.github/workflows/release-publish.yml`
- `.github/workflows/update-ci-dependencies.md`, only the tool pins described
  below
- `.github/workflows/update-ci-dependencies.lock.yml`, using its compiler
- `.github/aw/actions-lock.json`, using the compiler
- `.github/actions/mint-github-app-token/action.yml`
- `.azure-devops/*.yml`
- `package.json`, only to correct an inconsistent `engines.node` value
- `.nvmrc`, if present
- `docs/dependency-management.md`, only matching generator installation versions

Do not edit application code, npm dependencies, `package-lock.json`, or `dist`.
Do not edit generated files by hand.

## GitHub Action Pins

Inspect all actions in the permitted workflow and composite-action YAML files.
For each external action, resolve the latest stable release and its tag's commit
SHA. Update the 40-character SHA and the trailing `# vX.Y.Z` comment together.
Subpaths of one action repository, such as `github/codeql-action/init` and
`github/codeql-action/analyze`, must use the same release and SHA.

```bash
gh api repos/<owner>/<repo>/releases/latest --jq '.tag_name'
gh api repos/<owner>/<repo>/git/refs/tags/<tag> --jq '.object'
```

`releases/latest` can return a tag that is not an action version. For example,
CodeQL also publishes `codeql-bundle-*` releases. If necessary, list releases
and select the newest stable `vX.Y.Z` action release:

```bash
gh api 'repos/<owner>/<repo>/releases?per_page=100' --paginate --jq '.[] | select(.draft == false and .prerelease == false) | .tag_name | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))'
```

If a tag refers to an annotated tag object, dereference it through the Git tags
API until you reach a commit. Never use a tag-object SHA as an action pin.

Preserve `./` references to this repository's actions and their trusted checkout
steps. Do not change the trusted signing action's implementation. Leave
deliberately moving 1ES template `release` references unchanged.

## Azure DevOps Task Versions

In `.azure-devops/*.yml`, tasks use major versions such as `Npm@1`, `UseNode@1`,
and `EsrpCodeSigning@6`. For built-in tasks, check the `Tasks/` directories in
[`microsoft/azure-pipelines-tasks`][ado-tasks-repo] and the
[Azure Pipelines task reference][ado-tasks]. An `AzureCLIV3` directory confirms
that major version 3 exists.

Review release notes and required inputs before changing a task major version.
Add newly required inputs and replace deprecated or renamed inputs. Use the
input names in the reference documentation's YAML syntax; do not replace a
supported name with an alias. For example, `AzureCLI@3` requires
`connectionType: azureRM` and still documents `azureSubscription`.

Leave internal-extension tasks unchanged unless their release notes are
available. These include `EsrpCodeSigning`, `PoliCheck`,
`PublishSecurityAnalysisLogs`, `PostAnalysis`, and
`ComponentGovernanceComponentDetection`.

## Node.js Runtime Consistency

Do not upgrade the Node.js runtime. Check that the existing intended pin agrees
across:

- `actions/setup-node` inputs in the permitted workflows.
- `UseNode` inputs in `.azure-devops/*.yml`.
- `package.json`'s `engines.node`, preserving its comparison operator.
- `.nvmrc`, if present.

If these values differ, use Git history to identify the most recent deliberate
runtime change and align only the divergent values. Updating the `UseNode` task
major does not authorize changing its Node.js version input. Do not change
compiler-managed runtimes in the generated agentic workflow.

## Workflow Tool Versions

Refresh the pinned stable releases of `github/copilot-cli` and `github/gh-aw`.
Check their release notes for compatibility. Do not use drafts, prereleases,
branches, or an unversioned `latest` reference.

In this workflow's source, change only `engine.version`,
`engine.checksums-sha256`, and the compiler `--pin` value in `steps`. Do not
change its instructions, triggers, permissions, network rules, tool allowlist,
credentials, signing action, or safe-output policy. Keep the generator pins
identical here, in `.github/workflows/build.yml`, and in the installation
examples in `docs/dependency-management.md`.

For Copilot CLI, obtain the `SHA256SUMS.txt` asset's `digest` from the selected
release's GitHub API metadata:

```bash
gh api repos/github/copilot-cli/releases/tags/<tag> --jq '.assets[] | select(.name == "SHA256SUMS.txt") | .digest'
```

Remove the `sha256:` prefix and require exactly 64 lowercase hexadecimal
characters. Update the version and checksum together. Do not substitute an
archive checksum or trust a digest computed from a downloaded checksum file. If
the release has no valid manifest digest, stop and report the reason through
`noop` without publishing changes.

Install the selected generator versions in the agent environment before using
them, even if the setup step installed an earlier version:

```bash
gh extension install github/gh-aw --pin <compiler-version> --force
```

Compile the workflow after updating its source or compiler pin:

```bash
gh aw compile update-ci-dependencies --validate --no-check-update --force-refresh-action-pins --force-refresh-container-pins
```

Let the compiler maintain generated action pins, container digests, and runtime
versions. Do not use `--approve`, `--fix`, `--allow-action-refs`, or disabled
validation to bypass a required policy change. If installation, compilation, or
validation fails, or the compiler requires new capabilities or approval, report
the actual reason through `noop` and do not publish partial changes.

## Publish the Changes

Preserve formatting, trailing newlines, and unrelated changes. Before finalizing
the proposal, check that the release head has not changed. If it has changed,
report that through `noop` and leave the newer head alone. If the workflow source
or generator pins changed, reinstall the matching compiler and compile again.

Use the staged `push_to_pull_request_branch` output to propose only the scoped
changes. Set `pull_request_number` to the selected pull request number. Use
`chore: refresh CI pins` as the first line of `commit_message`, followed by a
blank line and `PR-Metrics-Pin-Base: ` followed by the full SHA you edited.
Do not push directly or call write APIs. Report no updates through `noop`.

[ado-tasks]: https://learn.microsoft.com/azure/devops/pipelines/tasks/reference/
[ado-tasks-repo]: https://github.com/microsoft/azure-pipelines-tasks
