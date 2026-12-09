/*
 * Copyright (c) Microsoft Corporation.
 * Licensed under the MIT License.
 */

import { deepEqual, instance, mock, when } from "ts-mockito";
import Inputs from "../../src/metrics/inputs.js";
import Logger from "../../src/utilities/logger.js";
import RunnerInvoker from "../../src/runners/runnerInvoker.js";
import { stubLocalization } from "../testUtilities/stubLocalization.js";

export interface InputsMocks {
  logger: Logger;
  runnerInvoker: RunnerInvoker;
}

/**
 * Creates mocked `Logger` and `RunnerInvoker` instances pre-configured with the
 * default stubs required for `Inputs.initialize()` to run without throwing.
 * Tests can override individual stubs as needed.
 * @returns The paired mocks.
 */
export const createInputsMocks = (): InputsMocks => {
  const logger: Logger = mock(Logger);
  const runnerInvoker: RunnerInvoker = mock(RunnerInvoker);

  when(runnerInvoker.getInput(deepEqual(["Base", "Size"]))).thenReturn("");
  when(runnerInvoker.getInput(deepEqual(["Growth", "Rate"]))).thenReturn("");
  when(runnerInvoker.getInput(deepEqual(["Test", "Factor"]))).thenReturn("");
  when(runnerInvoker.getInput(deepEqual(["Update", "Title"]))).thenReturn("");
  when(
    runnerInvoker.getInput(deepEqual(["Always", "Close", "Comment"])),
  ).thenReturn("");
  when(
    runnerInvoker.getInput(deepEqual(["File", "Matching", "Patterns"])),
  ).thenReturn("");
  when(
    runnerInvoker.getInput(deepEqual(["Test", "Matching", "Patterns"])),
  ).thenReturn("");
  when(
    runnerInvoker.getInput(deepEqual(["Code", "File", "Extensions"])),
  ).thenReturn("");
  stubLocalization(runnerInvoker);

  return { logger, runnerInvoker };
};

/**
 * Constructs an `Inputs` instance from the supplied mocks. Tests use this in
 * place of inline `new Inputs(instance(...), ...)` calls.
 * @param logger The mocked logger.
 * @param runnerInvoker The mocked runner invoker.
 * @returns The constructed `Inputs` instance.
 */
export const createSut = (
  logger: Logger,
  runnerInvoker: RunnerInvoker,
): Inputs => new Inputs(instance(logger), instance(runnerInvoker));
