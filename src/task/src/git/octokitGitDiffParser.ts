/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import parseGitDiff, {
  type AddedFile,
  type AnyChunk,
  type ChangedFile,
  type Chunk,
  type CopiedFile,
  type GitDiff,
  type RenamedFile,
} from "parse-git-diff";
import type GetPullResponse from "../wrappers/octokitInterfaces/getPullResponse.js";
import type HttpWrapper from "../wrappers/httpWrapper.js";
import type Logger from "../utilities/logger.js";
import type OctokitWrapper from "../wrappers/octokitWrapper.js";

/**
 * A parser for Git diffs read via Octokit.
 */
export default class OctokitGitDiffParser {
  private readonly _httpWrapper: HttpWrapper;
  private readonly _logger: Logger;

  private _firstLineOfFiles: Map<string, number> | null = null;

  /**
   * Initializes a new instance of the `OctokitGitDiffParser` class.
   * @param httpWrapper The HTTP wrapper.
   * @param logger The logger.
   */
  public constructor(httpWrapper: HttpWrapper, logger: Logger) {
    this._httpWrapper = httpWrapper;
    this._logger = logger;
  }

  /**
   * Gets the first changed line of a specific files.
   * @param octokitWrapper The wrapper around the Octokit library.
   * @param owner The owner of the repository.
   * @param repo The repository.
   * @param pullRequestId The pull request ID.
   * @param fileName The file name for which to retrieve the line number.
   * @returns The first changed line of the specified file.
   */
  public async getFirstChangedLine(
    octokitWrapper: OctokitWrapper,
    owner: string,
    repo: string,
    pullRequestId: number,
    fileName: string,
  ): Promise<number | null> {
    this._logger.logDebug("* OctokitGitDiffParser.getFirstChangedLine()");

    const lineNumbers: Map<string, number> = await this.getFirstChangedLines(
      octokitWrapper,
      owner,
      repo,
      pullRequestId,
    );
    return lineNumbers.get(fileName) ?? null;
  }

  private async getFirstChangedLines(
    octokitWrapper: OctokitWrapper,
    owner: string,
    repo: string,
    pullRequestId: number,
  ): Promise<Map<string, number>> {
    this._logger.logDebug("* OctokitGitDiffParser.getFirstChangedLines()");

    // If the information has already been retrieved, return the cached response.
    if (this._firstLineOfFiles !== null) {
      return this._firstLineOfFiles;
    }

    // Otherwise, retrieve and process the diffs.
    const diffs: string[] = await this.getDiffs(
      octokitWrapper,
      owner,
      repo,
      pullRequestId,
    );
    this._firstLineOfFiles = this.processDiffs(diffs);
    return this._firstLineOfFiles;
  }

  private async getDiffs(
    octokitWrapper: OctokitWrapper,
    owner: string,
    repo: string,
    pullRequestId: number,
  ): Promise<string[]> {
    this._logger.logDebug("* OctokitGitDiffParser.getDiffs()");

    // Get the PR diff by extracting the URL from the Octokit response and downloading it.
    const pullRequestInfo: GetPullResponse = await octokitWrapper.getPull(
      owner,
      repo,
      pullRequestId,
    );
    const diffResponse: string = await this._httpWrapper.getUrl(
      pullRequestInfo.data.diff_url,
    );

    // Split the response so that each file in a diff becomes a separate diff.
    const diffResponseLines: string[] = diffResponse.split(/^diff --git/gmu);

    /*
     * For each diff, reinstate the "diff --git" prefix that was removed by the split. The first diff is excluded as it
     * will always be the empty string.
     */
    return diffResponseLines
      .slice(1)
      .map(
        (diffResponseLine: string): string => `diff --git ${diffResponseLine}`,
      );
  }

  private processDiffs(diffs: string[]): Map<string, number> {
    this._logger.logDebug("* OctokitGitDiffParser.processDiffs()");

    const result: Map<string, number> = new Map<string, number>();

    // Process the diff for each file.
    for (const diff of diffs) {
      const diffParsed: GitDiff = parseGitDiff(diff);

      // Process the diff for a single file.
      for (const file of diffParsed.files) {
        switch (file.type) {
          case "AddedFile":
          case "ChangedFile": {
            // For an added or changed file, add the file path and the first changed line.
            const fileCasted: AddedFile | ChangedFile = file;
            const [chunk]: AnyChunk[] = fileCasted.chunks;
            if (chunk?.type === "BinaryFilesChunk") {
              this._logger.logDebug(
                `Skipping '${file.type}' '${fileCasted.path}' while performing diff parsing.`,
              );
              break;
            }

            if (chunk) {
              result.set(fileCasted.path, chunk.toFileRange.start);
            }

            break;
          }
          case "RenamedFile":
          case "CopiedFile": {
            // For a renamed or copied file, use the new path.
            const fileCasted: RenamedFile | CopiedFile = file;
            const [chunk]: AnyChunk[] = fileCasted.chunks;
            if (chunk?.type === "BinaryFilesChunk") {
              this._logger.logDebug(
                `Skipping '${file.type}' '${fileCasted.pathAfter}' while performing diff parsing.`,
              );
              break;
            }

            if (chunk) {
              result.set(
                fileCasted.pathAfter,
                (chunk as Chunk).toFileRange.start,
              );
            }

            break;
          }
          case "DeletedFile":
          default:
            this._logger.logDebug(
              `Skipping file type '${file.type}' while performing diff parsing.`,
            );
            break;
        }
      }
    }

    return result;
  }
}
