/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import * as InputsDefault from "../../src/metrics/inputsDefault.js";
import { createInputsMocks, createSut } from "./inputsTestSetup.js";
import { deepEqual, when } from "ts-mockito";
import type Inputs from "../../src/metrics/inputs.js";
import type Logger from "../../src/utilities/logger.js";
import type RunnerInvoker from "../../src/runners/runnerInvoker.js";
import { anyString } from "../testUtilities/mockito.js";
import assert from "node:assert/strict";
import { invalidPatternStrings } from "../testUtilities/fixtures/invalidInputs.js";
import { maxPatternCount } from "../../src/utilities/constants.js";

describe("inputs.ts", (): void => {
  let logger: Logger;
  let runnerInvoker: RunnerInvoker;

  beforeEach((): void => {
    ({ logger, runnerInvoker } = createInputsMocks());
  });

  describe("initialize()", (): void => {
    describe("fileMatchingPatterns", (): void => {
      invalidPatternStrings.forEach(
        (fileMatchingPatterns: string | null): void => {
          it(`should set the default when the input '${String(fileMatchingPatterns?.replace(/\n/gu, "\\n"))}' is invalid`, (): void => {
            // Arrange
            when(
              runnerInvoker.getInput(
                deepEqual(["File", "Matching", "Patterns"]),
              ),
            ).thenReturn(fileMatchingPatterns);

            // Act
            const inputs: Inputs = createSut(logger, runnerInvoker);

            // Assert
            assert.deepEqual(
              inputs.fileMatchingPatterns,
              InputsDefault.fileMatchingPatterns,
            );
          });
        },
      );

      {
        const testCases: string[] = [
          "abc",
          "abc def hik",
          "*.ada *.js *ts *.bb *txt",
        ];

        testCases.forEach((fileMatchingPatterns: string): void => {
          it(`should not split '${fileMatchingPatterns}'`, (): void => {
            // Arrange
            when(
              runnerInvoker.getInput(
                deepEqual(["File", "Matching", "Patterns"]),
              ),
            ).thenReturn(fileMatchingPatterns);

            // Act
            const inputs: Inputs = createSut(logger, runnerInvoker);

            // Assert
            assert.deepEqual(inputs.fileMatchingPatterns, [
              fileMatchingPatterns,
            ]);
          });
        });
      }

      {
        const testCases: string[] = [
          "*.ada\n*.js\n*.ts\n*.bb\n*.txt",
          "abc\ndef\nhij",
        ];

        testCases.forEach((fileMatchingPatterns: string): void => {
          it(`should split '${fileMatchingPatterns.replace(/\n/gu, "\\n")}' at the newline character`, (): void => {
            // Arrange
            const expectedOutput: string[] = fileMatchingPatterns.split("\n");
            when(
              runnerInvoker.getInput(
                deepEqual(["File", "Matching", "Patterns"]),
              ),
            ).thenReturn(fileMatchingPatterns);

            // Act
            const inputs: Inputs = createSut(logger, runnerInvoker);

            // Assert
            assert.deepEqual(inputs.fileMatchingPatterns, expectedOutput);
          });
        });
      }

      it("should replace all '\\' with '/'", (): void => {
        // Arrange
        when(
          runnerInvoker.getInput(deepEqual(["File", "Matching", "Patterns"])),
        ).thenReturn("folder1\\file.js\nfolder2\\*.js");

        // Act
        const inputs: Inputs = createSut(logger, runnerInvoker);

        // Assert
        assert.deepEqual(inputs.fileMatchingPatterns, [
          "folder1/file.js",
          "folder2/*.js",
        ]);
      });

      it("should remove trailing new lines", (): void => {
        // Arrange
        when(
          runnerInvoker.getInput(deepEqual(["File", "Matching", "Patterns"])),
        ).thenReturn("file.js\n");

        // Act
        const inputs: Inputs = createSut(logger, runnerInvoker);

        // Assert
        assert.deepEqual(inputs.fileMatchingPatterns, ["file.js"]);
      });

      it("should trim whitespace and filter empty lines", (): void => {
        // Arrange
        when(
          runnerInvoker.getInput(deepEqual(["File", "Matching", "Patterns"])),
        ).thenReturn("  pattern1  \n\n  pattern2  \n   \npattern3");

        // Act
        const inputs: Inputs = createSut(logger, runnerInvoker);

        // Assert
        assert.deepEqual(inputs.fileMatchingPatterns, [
          "pattern1",
          "pattern2",
          "pattern3",
        ]);
      });

      it("should truncate patterns exceeding the maximum count", (): void => {
        // Arrange
        const excessCount: number = maxPatternCount + 50;
        const patterns: string[] = Array.from(
          { length: excessCount },
          (_value: string, index: number) => `pattern${String(index)}`,
        );
        const maxPatternCountString: string = maxPatternCount.toLocaleString();
        const warnings: string[] = [];
        when(logger.logWarning(anyString())).thenCall(
          (message: string): void => {
            warnings.push(message);
          },
        );
        when(
          runnerInvoker.getInput(deepEqual(["File", "Matching", "Patterns"])),
        ).thenReturn(patterns.join("\n"));

        // Act
        const inputs: Inputs = createSut(logger, runnerInvoker);

        // Assert
        assert.deepEqual(
          inputs.fileMatchingPatterns,
          patterns.slice(0, maxPatternCount),
        );
        assert.equal(warnings.length, 1);
        assert.match(warnings[0] ?? "", /pattern count/iu);
        assert.match(
          warnings[0] ?? "",
          new RegExp(excessCount.toLocaleString(), "u"),
        );
        assert.match(warnings[0] ?? "", new RegExp(maxPatternCountString, "u"));
      });

      it("should keep patterns at the maximum count", (): void => {
        // Arrange
        const patterns: string[] = Array.from(
          { length: maxPatternCount },
          (_value: string, index: number) => `pattern${String(index)}`,
        );
        const warnings: string[] = [];
        when(logger.logWarning(anyString())).thenCall(
          (message: string): void => {
            warnings.push(message);
          },
        );
        when(
          runnerInvoker.getInput(deepEqual(["File", "Matching", "Patterns"])),
        ).thenReturn(patterns.join("\n"));

        // Act
        const inputs: Inputs = createSut(logger, runnerInvoker);

        // Assert
        assert.deepEqual(inputs.fileMatchingPatterns, patterns);
        assert.deepEqual(warnings, []);
      });
    });
  });
});
