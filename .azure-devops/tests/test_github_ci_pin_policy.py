# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from github_ci_pin_policy import validate_changes, validate_file_change


OLD_SHA = "a" * 40
NEW_SHA = "b" * 40
WORKFLOW = f"""jobs:
  build:
    permissions:
      contents: read
    steps:
      - uses: actions/setup-node@{OLD_SHA} # v7.0.0
        with:
          node-version: 24.18.0
      - run: |
          uses: actions/checkout@{OLD_SHA} # v7.0.0
"""


class GitHubCiPinPolicyTests(unittest.TestCase):
    def test_validate_action_pin_preserves_repository_and_updates_sha_and_version(self):
        candidate = WORKFLOW.replace(
            f"actions/setup-node@{OLD_SHA} # v7.0.0",
            f"actions/setup-node@{NEW_SHA} # v7.1.0",
        )
        self.assertEqual(
            validate_file_change(".github/workflows/build.yml", WORKFLOW, candidate, "24.18.1"),
            ([("actions/setup-node", "v7.1.0", NEW_SHA)], None, None),
        )

    def test_validate_action_pin_rejects_shell_text_permissions_and_unpaired_sha(self):
        for candidate in (
            WORKFLOW.replace(
                f"actions/checkout@{OLD_SHA} # v7.0.0", f"actions/checkout@{NEW_SHA} # v7.1.0"
            ),
            WORKFLOW.replace("contents: read", "contents: write"),
            WORKFLOW.replace(f"actions/setup-node@{OLD_SHA}", f"actions/setup-node@{NEW_SHA}"),
        ):
            with self.subTest(candidate=candidate), self.assertRaises(ValueError):
                validate_file_change(".github/workflows/build.yml", WORKFLOW, candidate, "24.18.1")

    def test_validate_node_pin_allows_alignment_but_not_runtime_upgrade(self):
        validate_file_change(
            ".github/workflows/build.yml", WORKFLOW, WORKFLOW.replace("24.18.0", "24.18.1"), "24.18.1"
        )
        with self.assertRaises(ValueError):
            validate_file_change(
                ".github/workflows/build.yml", WORKFLOW, WORKFLOW.replace("24.18.0", "25.0.0"), "24.18.1"
            )

    def test_validate_generated_lock_requires_independent_regeneration(self):
        with self.assertRaises(ValueError):
            validate_file_change(".github/workflows/update-ci-dependencies.lock.yml", WORKFLOW, WORKFLOW, "24.18.1")

    def test_validate_azure_task_cannot_change_inputs_or_internal_extension(self):
        old = "steps:\n  - task: UseNode@1\n    inputs:\n      version: 24.18.0\n  - task: EsrpCodeSigning@6\n"
        validate_file_change(".azure-devops/release.yml", old, old.replace("UseNode@1", "UseNode@2"), "24.18.1")
        for candidate in (
            old.replace("EsrpCodeSigning@6", "EsrpCodeSigning@7"),
            old.replace("    inputs:\n", "    inputs:\n      arbitrary: true\n"),
        ):
            with self.subTest(candidate=candidate), self.assertRaises(ValueError):
                validate_file_change(".azure-devops/release.yml", old, candidate, "24.18.1")

    def test_validate_agent_engine_version_requires_matching_checksum_change(self):
        digest = "a" * 64
        old = f'---\nengine:\n  version: "1.0.0"\n  checksums-sha256: {digest}\n---\nInstructions.\n'
        updated = old.replace("1.0.0", "1.1.0")
        with self.assertRaises(ValueError):
            validate_file_change(".github/workflows/update-ci-dependencies.md", old, updated, "24.18.1")
        result = validate_changes(
            [{"path": ".github/workflows/update-ci-dependencies.md", "before": old, "after": updated.replace(digest, "b" * 64)}],
            "24.18.1",
        )
        self.assertEqual(
            result["copilotPin"],
            {"tag": "v1.1.0", "checksumDigest": "b" * 64},
        )

    def test_validate_batch_rejects_conflicting_pins_for_the_same_repository(self):
        changes = [
            {"path": ".github/workflows/build.yml", "before": WORKFLOW, "after": WORKFLOW.replace(
                f"@{OLD_SHA} # v7.0.0", f"@{NEW_SHA} # v7.1.0", 1
            )},
            {"path": ".github/workflows/release-publish.yml", "before": WORKFLOW, "after": WORKFLOW.replace(
                f"@{OLD_SHA} # v7.0.0", f"@{NEW_SHA} # v7.2.0", 1
            )},
        ]
        with self.assertRaisesRegex(ValueError, "Conflicting release pins"):
            validate_changes(changes, "24.18.1")


if __name__ == "__main__":
    unittest.main()
