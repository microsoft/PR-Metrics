# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

import json
import re
import sys

import yaml
from yaml.nodes import MappingNode, ScalarNode, SequenceNode


WORKFLOWS = {
    ".github/workflows/build.yml",
    ".github/workflows/pr-automation.yml",
    ".github/workflows/release-publish.yml",
}
COMPOSITE = ".github/actions/mint-github-app-token/action.yml"
AGENT = ".github/workflows/update-ci-dependencies.md"
DOC = "docs/dependency-management.md"
BUILT_IN_TASKS = {"AzureCLI", "Npm", "UseNode", "UsePythonVersion", "npmAuthenticate"}
VERSION = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
ACTION = r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*"
PATTERNS = {
    "action": rf"(?P<prefix> *(?:- )?uses: )(?P<action>{ACTION})@(?P<sha>[0-9a-f]{{40}})"
    rf"(?P<separator> +\# )v(?P<version>{VERSION})",
    "task": r"(?P<prefix> *- task: )(?P<task>[A-Za-z][A-Za-z0-9]*)@(?P<version>0|[1-9][0-9]*)",
    "node-yaml": rf"(?P<prefix> *(?:node-version|version): )(?P<version>{VERSION})",
    "node-json": rf'(?P<prefix> +"node": "[<>=~^]*)(?P<version>{VERSION})(?P<suffix>"[,]?)',
    "node-file": rf"(?P<prefix>v?)(?P<version>{VERSION})",
    "compiler": rf"(?P<prefix> *gh extension install github/gh-aw --pin v)(?P<version>{VERSION})",
    "engine": rf'(?P<prefix> +version: ")(?P<version>{VERSION})(?P<suffix>")',
    "engine-digest": r"(?P<prefix> +checksums-sha256: )(?P<sha>[0-9a-f]{64})",
}


def _mapping(node):
    if not isinstance(node, MappingNode):
        return {}
    result = {}
    for key, value in node.value:
        if not isinstance(key, ScalarNode) or key.value in result:
            raise ValueError("CI pin input contains a duplicate or unsupported YAML key.")
        result[key.value] = value
    return result


def _sequence(node):
    return node.value if isinstance(node, SequenceNode) else ()


def _value(node):
    return node.value if isinstance(node, ScalarNode) else ""


def _mark(lines, node, kind, offset=0):
    if isinstance(node, ScalarNode) and node.start_mark.line == node.end_mark.line:
        lines[node.start_mark.line + offset] = kind


def _compiler_commands(lines, node, source, offset=0):
    if isinstance(node, ScalarNode) and node.style in ("|", ">"):
        for index in range(node.start_mark.line + 1 + offset, node.end_mark.line + offset):
            if re.fullmatch(PATTERNS["compiler"], source[index].rstrip("\r\n")):
                lines[index] = "compiler"


def _github_steps(lines, steps, source, allow_compiler):
    for node in _sequence(steps):
        step = _mapping(node)
        action = step.get("uses")
        _mark(lines, action, "action")
        if _value(action).startswith("actions/setup-node@"):
            _mark(lines, _mapping(step.get("with")).get("node-version"), "node-yaml")
        if allow_compiler:
            _compiler_commands(lines, step.get("run"), source)


def _azure_steps(lines, node, seen):
    if id(node) in seen:
        return
    seen.add(id(node))
    for key, child in _mapping(node).items():
        if key == "steps":
            for step_node in _sequence(child):
                step = _mapping(step_node)
                task = step.get("task")
                task_name = _value(task).split("@", 1)[0]
                if task_name in BUILT_IN_TASKS:
                    _mark(lines, task, "task")
                if task_name == "UseNode":
                    _mark(lines, _mapping(step.get("inputs")).get("version"), "node-yaml")
        _azure_steps(lines, child, seen)
    for child in _sequence(node):
        _azure_steps(lines, child, seen)


def _approved_lines(path, before, lines):
    approved = {}
    if path in WORKFLOWS or path == COMPOSITE:
        root = _mapping(yaml.compose(before, Loader=yaml.SafeLoader))
        if path == COMPOSITE:
            _github_steps(approved, _mapping(root.get("runs")).get("steps"), lines, False)
        else:
            for job in _mapping(root.get("jobs")).values():
                _github_steps(approved, _mapping(job).get("steps"), lines, path.endswith("/build.yml"))
    elif re.fullmatch(r"\.azure-devops/[A-Za-z0-9_.-]+\.yml", path):
        _azure_steps(approved, yaml.compose(before, Loader=yaml.SafeLoader), set())
    elif path == AGENT:
        delimiter = next((index for index in range(1, len(lines)) if lines[index].rstrip("\r\n") == "---"), None)
        if not lines or lines[0].rstrip("\r\n") != "---" or delimiter is None:
            raise ValueError("The CI pin workflow must have trusted YAML front matter.")
        root = _mapping(yaml.compose("".join(lines[1:delimiter]), Loader=yaml.SafeLoader))
        engine = _mapping(root.get("engine"))
        _mark(approved, engine.get("version"), "engine", 1)
        _mark(approved, engine.get("checksums-sha256"), "engine-digest", 1)
        for step in _sequence(root.get("steps")):
            _compiler_commands(approved, _mapping(step).get("run"), lines, 1)
    elif path == DOC:
        in_section = False
        in_code = False
        for index, line in enumerate(lines):
            text = line.rstrip("\r\n")
            if text.startswith("#"):
                in_section = text == "### Agentic Workflow Compilation"
            if in_section and text.startswith("```"):
                in_code = text == "```bash"
            if in_section and in_code and re.fullmatch(PATTERNS["compiler"], text):
                approved[index] = "compiler"
    elif path == "package.json":
        package = json.loads(before)
        node_version = package.get("engines", {}).get("node")
        if not isinstance(node_version, str):
            raise ValueError("The package does not declare a Node.js engine.")
        for index, first in enumerate(lines[:-1]):
            if re.fullmatch(r' +"engines": \{', first.rstrip("\r\n")):
                match = re.fullmatch(PATTERNS["node-json"], lines[index + 1].rstrip("\r\n"))
                if match and node_version == re.match(r"[<>=~^]*", node_version).group() + match["version"]:
                    approved[index + 1] = "node-json"
        if len(approved) != 1:
            raise ValueError("Expected one exact package engines.node field.")
    elif path == ".nvmrc":
        if len(lines) == 1:
            approved[0] = "node-file"
    else:
        raise ValueError(f"{path} is not an allowed source pin file. Generated files require independent compilation.")
    return approved


def _version_order(version):
    return tuple(map(int, version.split(".")))


def validate_file_change(path, before, after, trusted_node_version):
    before_lines = before.splitlines(keepends=True)
    after_lines = after.splitlines(keepends=True)
    if len(before_lines) != len(after_lines):
        raise ValueError(f"{path} adds or removes lines outside the pin policy.")
    approved = _approved_lines(path, before, before_lines)
    action_pins = []
    copilot = {}
    compiler_tag = None
    changed = set()
    for index, (first, second) in enumerate(zip(before_lines, after_lines)):
        if first == second:
            continue
        kind = approved.get(index)
        pattern = PATTERNS.get(kind, r"(?!)") + r"(?P<eol>\r?\n)?"
        old = re.fullmatch(pattern, first)
        new = re.fullmatch(pattern, second)
        if not old or not new or any(
            old[key] != new[key] for key in old.groupdict() if key not in {"version", "sha"}
        ):
            raise ValueError(f"{path}:{index + 1} changes content outside the permitted pin.")
        if kind.startswith("node-"):
            if new["version"] != trusted_node_version:
                raise ValueError(f"{path}:{index + 1} does not align with the trusted Node.js pin.")
        elif "version" in new.groupdict() and _version_order(new["version"]) <= _version_order(old["version"]):
            raise ValueError(f"{path}:{index + 1} does not advance the exact stable version.")
        if kind == "action":
            if old["sha"] == new["sha"]:
                raise ValueError(f"{path}:{index + 1} must change the action digest together with its version.")
            action_pins.append(("/".join(new["action"].split("/")[:2]), "v" + new["version"], new["sha"]))
        elif kind == "engine":
            copilot["tag"] = "v" + new["version"]
        elif kind == "engine-digest":
            copilot["checksumDigest"] = new["sha"]
        elif kind == "compiler":
            tag = "v" + new["version"]
            if compiler_tag and compiler_tag != tag:
                raise ValueError(f"{path} proposes conflicting compiler versions.")
            compiler_tag = tag
        changed.add(kind)
    if ("engine" in changed) != ("engine-digest" in changed):
        raise ValueError("The Copilot CLI version and checksum must change together.")
    if path == "package.json" and changed:
        original = json.loads(before)
        candidate = json.loads(after)
        original["engines"]["node"] = candidate["engines"]["node"]
        if original != candidate:
            raise ValueError("Only the top-level package engines.node field can change.")
    return action_pins, copilot or None, compiler_tag


def validate_changes(changes, trusted_node_version):
    if not re.fullmatch(VERSION, trusted_node_version):
        raise ValueError("A trusted exact Node.js version is required for CI pin validation.")
    pins = {}
    paths = set()
    copilot_pin = None
    compiler_tag = None
    for change in changes:
        path = change["path"]
        if path in paths:
            raise ValueError(f"{path} appears more than once in the pin proposal.")
        paths.add(path)
        action_pins, engine, compiler = validate_file_change(
            path, change["before"], change["after"], trusted_node_version
        )
        if engine:
            copilot_pin = engine
        if compiler:
            if compiler_tag and compiler_tag != compiler:
                raise ValueError("The proposal changes compiler pins to different versions.")
            compiler_tag = compiler
        for repository, tag, commit in action_pins:
            key = repository.lower()
            pin = {"repository": repository, "tag": tag, "commit": commit}
            existing = pins.get(key)
            if existing and (existing["tag"], existing["commit"]) != (tag, commit):
                raise ValueError(f"Conflicting release pins for {repository}.")
            pins[key] = pin
    return {"actionPins": list(pins.values()), "copilotPin": copilot_pin, "compilerTag": compiler_tag}


def main():
    maximum = 16 * 1024 * 1024
    try:
        data = sys.stdin.buffer.read(maximum + 1)
        if not data or len(data) > maximum:
            raise ValueError("The pin policy input is empty or exceeds its size limit.")
        request = json.loads(data)
        pins = validate_changes(request["changes"], request["trustedNodeVersion"])
    except (ValueError, KeyError, TypeError, yaml.YAMLError) as error:
        print(f"CI pin policy rejected the proposal: {error}", file=sys.stderr)
        return 1
    json.dump(pins, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
