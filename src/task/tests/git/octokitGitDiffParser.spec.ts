/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import { instance, mock, verify, when } from "ts-mockito";
import type GetPullResponse from "../../src/wrappers/octokitInterfaces/getPullResponse.js";
import HttpWrapper from "../../src/wrappers/httpWrapper.js";
import Logger from "../../src/utilities/logger.js";
import OctokitGitDiffParser from "../../src/git/octokitGitDiffParser.js";
import OctokitWrapper from "../../src/wrappers/octokitWrapper.js";
import assert from "node:assert/strict";

/* eslint-disable @typescript-eslint/naming-convention -- Required for alignment with Octokit. */

describe("octokitGitDiffParser.ts", (): void => {
  let httpWrapper: HttpWrapper;
  let logger: Logger;
  let octokitWrapper: OctokitWrapper;

  beforeEach((): void => {
    httpWrapper = mock(HttpWrapper);
    logger = mock(Logger);
    octokitWrapper = mock(OctokitWrapper);
  });

  describe("getFirstChangedLine()", (): void => {
    {
      interface TestCaseType {
        diff: string;
        fileCount: number;
        lineNumber: number;
      }

      const testCases: TestCaseType[] = [
        {
          diff:
            "diff --git file.ts file.ts\n" +
            "index 6b76988..47f1131b 100646\n" +
            "--- file.ts\n" +
            "+++ file.ts\n" +
            "@@ -11,2 +11,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3",
          fileCount: 1,
          lineNumber: 11,
        },
        {
          diff:
            "diff --git oldFile.ts oldFile.ts\n" +
            "index 6b76988..47f1131b 100646\n" +
            "--- oldFile.ts\n" +
            "+++ oldFile.ts\n" +
            "@@ -11,2 +11,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3\n" +
            "diff --git oldFile.ts file.ts\n" +
            "index 6b76988..47f1131b 100646\n" +
            "--- file.ts\n" +
            "+++ file.ts\n" +
            "@@ -100,2 +100,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3",
          fileCount: 2,
          lineNumber: 100,
        },
        {
          diff:
            "diff --git oldFile.ts oldFile.ts\n" +
            "index 6b76988..47f1131b 100646\n" +
            "--- oldFile.ts\n" +
            "+++ oldFile.ts\n" +
            "@@ -11,2 +11,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3\n" +
            "diff --git file.ts file.ts\n" +
            "index 6b76988..47f1131b 100646\n" +
            "--- file.ts\n" +
            "+++ file.ts\n" +
            "@@ -100,2 +100,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3\n" +
            "diff --git otherFile.ts otherFile.ts\n" +
            "index 6b76988..47f1131b 100646\n" +
            "--- otherFile.ts\n" +
            "+++ otherFile.ts\n" +
            "@@ -200,2 +200,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3",
          fileCount: 3,
          lineNumber: 100,
        },
      ];

      testCases.forEach(
        ({ diff, fileCount, lineNumber }: TestCaseType): void => {
          it(`should return the correct line number when ${String(fileCount)} changed files are present`, async (): Promise<void> => {
            // Arrange
            when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
              async (): Promise<GetPullResponse> =>
                Promise.resolve({
                  data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
                } as GetPullResponse),
            );
            when(
              httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
            ).thenCall(async (): Promise<string> => Promise.resolve(diff));
            const octokitGitDiffParser: OctokitGitDiffParser =
              new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

            // Act
            const result: number | null =
              await octokitGitDiffParser.getFirstChangedLine(
                instance(octokitWrapper),
                "owner",
                "repo",
                1,
                "file.ts",
              );

            // Assert
            assert.equal(result, lineNumber);
          });
        },
      );
    }

    it("should return the correct line number when considering a renamed file", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git a/oldFile.ts b/file.ts\n" +
            "similarity index 99%\n" +
            "rename from oldFile.ts\n" +
            "rename to file.ts\n" +
            "index b2985bb0..54d73d2a 100754\n" +
            "--- a/oldFile.ts\n" +
            "+++ b/file.ts\n" +
            "@@ -11,2 +11,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.ts",
        );

      // Assert
      assert.equal(result, 11);
    });

    {
      interface CopyTestCase {
        description: string;
        diff: string;
        expected: number | null;
        fileName: string;
      }

      const copyTestCases: CopyTestCase[] = [
        {
          description: "a copied file has changes",
          diff:
            "diff --git a/oldFile.ts b/file.ts\n" +
            "similarity index 99%\n" +
            "copy from oldFile.ts\n" +
            "copy to file.ts\n" +
            "index b2985bb0..54d73d2a 100754\n" +
            "--- a/oldFile.ts\n" +
            "+++ b/file.ts\n" +
            "@@ -11,2 +12,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3",
          expected: 12,
          fileName: "file.ts",
        },
        {
          description: "a copied file has no changes",
          diff:
            "diff --git a/oldFile.ts b/file.ts\n" +
            "similarity index 100%\n" +
            "copy from oldFile.ts\n" +
            "copy to file.ts",
          expected: null,
          fileName: "file.ts",
        },
        {
          description: "a copied file is binary",
          diff:
            "diff --git a/oldFile.png b/file.png\n" +
            "similarity index 99%\n" +
            "copy from oldFile.png\n" +
            "copy to file.png\n" +
            "index fec24ae2..86ffe12a 100644\n" +
            "Binary files a/oldFile.png and b/file.png differ",
          expected: null,
          fileName: "file.png",
        },
      ];

      copyTestCases.forEach(
        ({ description, diff, expected, fileName }: CopyTestCase): void => {
          it(`getFirstChangedLine_When ${description}_Returns the destination line`, async (): Promise<void> => {
            when(octokitWrapper.getPull("owner", "repo", 1)).thenResolve({
              data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
            } as GetPullResponse);
            when(
              httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
            ).thenResolve(diff);
            const parser: OctokitGitDiffParser = new OctokitGitDiffParser(
              instance(httpWrapper),
              instance(logger),
            );

            const result: number | null = await parser.getFirstChangedLine(
              instance(octokitWrapper),
              "owner",
              "repo",
              1,
              fileName,
            );

            assert.equal(result, expected);
          });
        },
      );
    }

    it("should return the correct line number when considering a renamed file with no changes", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git a/oldFile.ts b/file.ts\n" +
            "similarity index 100%\n" +
            "rename from oldFile.ts\n" +
            "rename to file.ts",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.ts",
        );

      // Assert
      assert.equal(result, null);
    });

    it("should return the correct line number when considering an added file", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git a/file.ts b/file.ts\n" +
            "new file mode 100754\n" +
            "index 00000000..8318c87e\n" +
            "--- /dev/null\n" +
            "+++ b/file.ts\n" +
            "@@ -0,0 +1 @@\n" +
            "+Line 1\n" +
            "\\ No newline at end of file",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.ts",
        );

      // Assert
      assert.equal(result, 1);
    });

    it("should return null when considering a deleted file", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git a/file.ts b/file.ts\n" +
            "deleted file mode 100754\n" +
            "index 68adfef0..00000000\n" +
            "--- a/file.ts\n" +
            "+++ /dev/null\n" +
            "@@ -1,1 +0,0 @@\n" +
            "-Line 1",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.ts",
        );

      // Assert
      assert.equal(result, null);
    });

    it("should return null when considering an added binary file", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git a/file.png b/file.png\n" +
            "new file mode 100644\n" +
            "index 00000000..8318c87e\n" +
            "Binary files /dev/null and b/file.png differ",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.png",
        );

      // Assert
      assert.equal(result, null);
    });

    it("should return null when considering a changed binary file", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git a/file.png b/file.png\n" +
            "index fec24ae2..86ffe12a 100644\n" +
            "Binary files a/file.png and b/file.png differ",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.png",
        );

      // Assert
      assert.equal(result, null);
    });

    it("should return null when considering a renamed binary file", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git a/oldFile.png b/file.png\n" +
            "similarity index 99%\n" +
            "rename from oldFile.png\n" +
            "rename to file.png\n" +
            "index fec24ae2..86ffe12a 100644\n" +
            "Binary files a/oldFile.png and b/file.png differ",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.png",
        );

      // Assert
      assert.equal(result, null);
    });

    it("should cache parsed paths after a skipped binary file", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git a/file.png b/file.png\n" +
            "new file mode 100644\n" +
            "index 00000000..8318c87e\n" +
            "Binary files /dev/null and b/file.png differ\n" +
            "diff --git oldFile.ts file.ts\n" +
            "index 6b76988..47f1131b 100646\n" +
            "--- oldFile.ts\n" +
            "+++ file.ts\n" +
            "@@ -11,2 +11,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result1: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.png",
        );
      const result2: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "file.ts",
        );

      // Assert
      assert.equal(result1, null);
      assert.equal(result2, 11);
      verify(octokitWrapper.getPull("owner", "repo", 1)).once();
      verify(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).once();
    });

    it("should return null when an unknown file is specified", async (): Promise<void> => {
      // Arrange
      when(octokitWrapper.getPull("owner", "repo", 1)).thenCall(
        async (): Promise<GetPullResponse> =>
          Promise.resolve({
            data: { diff_url: "https://github.com/microsoft/PR-Metrics" },
          } as GetPullResponse),
      );
      when(
        httpWrapper.getUrl("https://github.com/microsoft/PR-Metrics"),
      ).thenCall(async (): Promise<string> =>
        Promise.resolve(
          "diff --git oldFile.ts file.ts\n" +
            "index 6b76988..47f1131b 100646\n" +
            "--- oldFile.ts\n" +
            "+++ file.ts\n" +
            "@@ -11,2 +11,3 @@ Line 1\n" +
            "+Line 2\n" +
            " Line 3",
        ),
      );
      const octokitGitDiffParser: OctokitGitDiffParser =
        new OctokitGitDiffParser(instance(httpWrapper), instance(logger));

      // Act
      const result: number | null =
        await octokitGitDiffParser.getFirstChangedLine(
          instance(octokitWrapper),
          "owner",
          "repo",
          1,
          "oldFile.ts",
        );

      // Assert
      assert.equal(result, null);
    });
  });
});

/* eslint-enable @typescript-eslint/naming-convention */
