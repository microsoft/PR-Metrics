/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import * as InputsDefault from "../../src/metrics/inputsDefault.js";
import { createInputsMocks, createSut } from "./inputsTestSetup.js";
import { deepEqual, verify, when } from "ts-mockito";
import type Inputs from "../../src/metrics/inputs.js";
import type Logger from "../../src/utilities/logger.js";
import type RunnerInvoker from "../../src/runners/runnerInvoker.js";
import assert from "node:assert/strict";
import { localize } from "../testUtilities/stubLocalization.js";

describe("inputs.ts", (): void => {
  let logger: Logger;
  let runnerInvoker: RunnerInvoker;

  beforeEach((): void => {
    ({ logger, runnerInvoker } = createInputsMocks());
  });

  describe("initialize()", (): void => {
    describe("alwaysCloseComment", (): void => {
      {
        const testCases: (string | null)[] = [
          null,
          "",
          " ",
          "false",
          "False",
          "FALSE",
          "fALSE",
        ];

        testCases.forEach((alwaysCloseComment: string | null): void => {
          it(`should set the default when the input is '${String(alwaysCloseComment)}'`, (): void => {
            // Arrange
            when(
              runnerInvoker.getInput(deepEqual(["Always", "Close", "Comment"])),
            ).thenReturn(alwaysCloseComment);

            // Act
            const inputs: Inputs = createSut(logger, runnerInvoker);

            // Assert
            assert.equal(
              inputs.alwaysCloseComment,
              InputsDefault.alwaysCloseComment,
            );
          });
        });
      }

      {
        const testCases: string[] = ["abc", "null", "undefined"];

        testCases.forEach((alwaysCloseComment: string): void => {
          it(`should report the default when the input '${alwaysCloseComment}' is invalid`, (): void => {
            // Arrange
            when(
              runnerInvoker.getInput(deepEqual(["Always", "Close", "Comment"])),
            ).thenReturn(alwaysCloseComment);

            // Act
            const inputs: Inputs = createSut(logger, runnerInvoker);

            // Assert
            assert.equal(
              inputs.alwaysCloseComment,
              InputsDefault.alwaysCloseComment,
            );
            verify(
              logger.logInfo(
                localize("metrics.inputs.adjustingAlwaysCloseComment"),
              ),
            ).once();
          });
        });
      }

      {
        const testCases: string[] = ["true", "True", "TRUE", "tRUE"];

        testCases.forEach((alwaysCloseComment: string): void => {
          it(`should set to true when the input is '${alwaysCloseComment}'`, (): void => {
            // Arrange
            when(
              runnerInvoker.getInput(deepEqual(["Always", "Close", "Comment"])),
            ).thenReturn(alwaysCloseComment);

            // Act
            const inputs: Inputs = createSut(logger, runnerInvoker);

            // Assert
            assert.equal(inputs.alwaysCloseComment, true);
          });
        });
      }
    });
  });
});
