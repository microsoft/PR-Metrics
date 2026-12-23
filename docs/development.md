# Development

This file details implementation, testing, and other development details to
facilitate contributions in accordance with
[the contributing guidelines][contributing].

## Implementation

This task is written in [TypeScript][typescript] using the
[Azure Pipelines Task SDK][sdk] and [Octokit][octokit].

It works by querying Git for changes using the command
`git diff --numstat --ignore-all-space origin/<target>...pull/<pull_request_id>/merge`.
Files with `test` in the file or directory name or `.spec` in the filename
(irrespective of case) are considered test files. All other files are considered
product code files.

Note that this task is designed to give a quick estimate of the size of a change
and its test coverage. It is not an authoritative metric and should not be
treated as such. For example, the task should not be used to replace
comprehensive and thorough code coverage metrics. Instead, the task should
merely be considered a guideline for influencing optimal PR behavior.

Run `npm run build` from the repository root to build the task. `npm run clean`
removes `debug`, `release`, and `ms-omex.PRMetrics.vsix`. It keeps the tracked
GitHub Action files in `dist`.

The repository-root [`.npmrc`][npmrc] does not set a registry. npm uses the
public registry by default, so local development needs no registry setup. See
[Dependency Management][dependencymanagement] for CI registry settings.

The code formatting complies with strict [ESLint][eslint] TypeScript rules. The
formatting can be checked and automatically fixed by running `npm run lint`
from the repository root. [TypeDoc][typedoc] comments are present on public
methods and are converted to HTML during the `npm run build` process.
[Dependency injection][depinjection] is used throughout the project to
facilitate testability.

## Wrappers

This task has the unique property that it runs under both GitHub Actions and
Azure Pipelines. A single codebase supports both platforms, allowing
improvements or bugfixes to be applied everywhere, immediately after each
release.

In turn, the Azure Pipelines task can run against Azure DevOps or GitHub
repositories.

This mechanism is facilitated by the aforementioned dependency injection and a
set of wrappers that abstract the underlying platform. There are two such
abstractions present:

- [**repos**][reposfolder]: Manages access to the underlying repository
  functionality. [`reposInvoker.ts`][reposinvoker] decides whether to forward
  the requests to [`azureReposInvoker.ts`][azurereposinvoker] or
  [`gitHubReposInvoker.ts`][githubreposinvoker] based on the location of the
  repository in use.
- [**runners**][runnersfolder]: Manages access to the runner (or platform) on
  which the functionality is being executed. [`runnerInvoker.ts`][runnerinvoker]
  decides whether to forward the requests to
  [`azurePipelinesRunnerInvoker.ts`][azurepipelinesrunnerinvoker] or
  [`gitHubRunnerInvoker.ts`][githubrunnerinvoker] based on the platform in use.

These abstractions can potentially be reused for other projects as well,
although the functionality in these is currently scoped to the requirements of
this project. Therefore, reuse would likely entail the expansion of the
interfaces to add additional methods, while retaining the same access pattern.

## Building and Publishing Releases

Run `Release – Initiate` on `main` to open a release PR. The workflow writes the
release version to `.github/release-publish-trigger.txt` and advances
`.github/release-version.json` to the next version. When the marker changes on
`main`, GitHub Actions and Azure Pipelines start separate release builds.

GitHub Actions runs `.github/workflow-scripts/Get-ReleaseVersion.ps1` to get the
version for the release tag. The script checks the marker against the package,
both lockfile versions, the extension manifest, and both task manifests. The
marker must contain one stable `Major.Minor.Patch` version. Azure Pipelines uses
the marker only to trigger the release build.

To build the VSIX locally without signing or publishing it, run:

```bash
npm run build:release
npm run build:vsix
```

The second command packages `release` as `ms-omex.PRMetrics.vsix` in the
repository root. GitHub Actions signs the VSIX with Cosign and publishes it with
its [verification files][verification] and software bill of materials. Azure
Pipelines signs and verifies its own VSIX before publishing it to the Visual
Studio Marketplace.

## Deploying to Azure Pipelines

Only the [release pipeline][azurerelease] can use the `PR Metrics Marketplace`
service connection. It uses workload identity federation to get an Azure DevOps
access token. The managed identity also needs permission to update the extension
for the `ms-omex` publisher.

PR and production builds do not upload tasks or write to live PRs. The
production build skips branches other than `main`.

The steps below are for authorized administrators who need to upload a task
directly to an Azure DevOps organization, independently of Marketplace releases.
Run them outside PR validation.

1. Confirm that you have administrator access to the target organization.
1. From the repository root, run `npm ci` to install the local
   [TFX CLI][tfxcli].
1. Run `node node_modules/tfx-cli login`. At the prompts, enter the service URL
   and a [personal access token][tfxpat] with the "Agent Pools (Read & manage)"
   scope. TFX caches the token on disk in plain text. Use a private account on a
   trusted computer.
1. Run `npm run deploy`. This command attempts to delete the existing task
   before it uploads the replacement.
1. Run `node node_modules/tfx-cli logout` to clear the cached credential, even
   if the deployment failed.

## Testing

This task is tested via unit tests constructed using the [Mocha][mocha] test
framework and the [ts-mockito][tsmockito] mocking library. Tests follow the
[Arrange-Act-Assert pattern][aaa], and they can be run using `npm test` from the
repository root. This command will output both the test results and code
coverage metrics.

The code coverage is currently extremely high, and a high rate of coverage
should be maintained for all changes. There are a large number of edge cases
which were only discovered through experience and the unit tests ensure that
these edge case fixes do not regress. Moreover, validating this extension on the
server is significantly more time consuming than validating locally.

Assert public results and external effects first. Assert log content at its
output boundary when routing, redaction, formatting, or an actionable warning is
the requirement. For example, assert the parsed input value for a valid input,
but retain a warning check when invalid input is truncated and data is lost.

Test validation and static analysis will be automatically performed whenever a
PR is opened against the `main` branch. These validations must succeed for the
PR to be merged.

### Integration Tests

After `npm ci`, run `npm run test:integration` from the repository root. The
command type-checks the integration scripts, rebuilds `dist` and `release`, and
runs the packaged code. To test an existing build, use
`node scripts/integration/run.ts github` or
`node scripts/integration/run.ts azure`. Node.js 24 runs the TypeScript scripts
directly. No deployment or token is required.

The [integration suite][integration] creates temporary Git repositories and runs
each scenario in a new process. It tests GitHub Actions with GitHub and Azure
Pipelines with both GitHub and Azure Repos. A GitHub fixture intercepts HTTP
requests. A local Azure Repos server handles SDK route discovery and PR
requests. Each fixture retains the PR state across runs.

The tests check skips, missing sources, shallow history, access errors, and PR
updates. They verify line counts, titles, descriptions, labels, and comments
across changes to files and inputs. A retry must not write anything. Removing an
obsolete automated comment must preserve human replies.

The Azure Pipelines PR build runs the installed task on Ubuntu and Windows. Each
agent also runs the candidate with the same Node.js executable. The GitHub Build
job runs the local action on the PR checkout. These checks use simulated GitHub
responses. The separate live GitHub job still updates eligible PRs.

The Azure Pipelines `main` build runs the simulated scenarios without loading
the installed task. GitHub Actions tests both packages on Node.js 24, the
runtime declared in both manifests. The tests do not verify live permissions,
installation of a new task, or handler selection on other Azure DevOps servers.

## Debugging

To gain greater insight into the cause of failures, you can set the
`system.debug` variable to `true` for your build pipeline. This will output
significant additional debugging information, including a full trace of the
methods called, which can be used for posting bug reports, etc.

If a failure occurs during the task, full debugging information will be
outputted by default irrespective of the value of the `system.debug` variable.

[aaa]: https://automationpanda.com/2020/07/07/arrange-act-assert-a-pattern-for-writing-good-tests/
[azurepipelinesrunnerinvoker]: ../src/task/src/runners/azurePipelinesRunnerInvoker.ts
[azurerelease]: ../.azure-devops/release.yml
[azurereposinvoker]: ../src/task/src/repos/azureReposInvoker.ts
[contributing]: ../.github/CONTRIBUTING.md
[dependencymanagement]: dependency-management.md
[depinjection]: https://en.wikipedia.org/wiki/Dependency_injection
[eslint]: https://eslint.org/
[githubreposinvoker]: ../src/task/src/repos/gitHubReposInvoker.ts
[githubrunnerinvoker]: ../src/task/src/runners/gitHubRunnerInvoker.ts
[integration]: ../scripts/integration/run.ts
[mocha]: https://mochajs.org/
[npmrc]: https://github.com/microsoft/PR-Metrics/blob/main/.npmrc
[octokit]: https://github.com/octokit
[reposfolder]: ../src/task/src/repos/
[reposinvoker]: ../src/task/src/repos/reposInvoker.ts
[runnerinvoker]: ../src/task/src/runners/runnerInvoker.ts
[runnersfolder]: ../src/task/src/runners/
[sdk]: https://github.com/microsoft/azure-pipelines-task-lib
[tfxcli]: https://github.com/Microsoft/tfs-cli
[tfxpat]: https://docs.microsoft.com/azure/devops/extend/publish/command-line
[tsmockito]: https://github.com/NagRock/ts-mockito
[typedoc]: https://typedoc.org/
[typescript]: https://www.typescriptlang.org/
[verification]: verification.md
