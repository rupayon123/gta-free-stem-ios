#!/usr/bin/env python3
"""Require every selected XCTest method, and only those methods, to pass."""

import argparse
import json
import subprocess
import sys
from pathlib import Path


def check_results(report, selected):
    tests = set()
    problems = []

    def visit(node, target=None):
        kind = node["nodeType"]
        name = node["name"]
        result = node.get("result")
        if kind in ("Unit test bundle", "UI test bundle"):
            target = name
        if kind == "Test Case":
            method = node["nodeIdentifier"].removesuffix("()")
            if not target or len(method.split("/")) != 2:
                raise ValueError(f"Cannot identify test case {method!r} in bundle {target!r}")
            name = f"{target}/{method}"
            tests.add(name)
        if result != "Passed" and (result is not None or kind in ("Test Case", "Test Case Run")):
            problems.append(f"{name}: {result or 'missing result'}")
        if kind in ("Failure Message", "Skip Message", "Expected Failure"):
            problems.append(f"{kind}: {name}")
        for child in node.get("children", []):
            visit(child, target)

    for node in report["testNodes"]:
        visit(node)
    if not tests:
        problems.append("The result contains zero test cases")
    problems.extend(f"Missing test: {test}" for test in sorted(selected - tests))
    problems.extend(f"Unexpected test: {test}" for test in sorted(tests - selected))
    if problems:
        raise ValueError("\n".join(problems))
    return tests


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--result-bundle", type=Path)
    source.add_argument("--tests-json", type=Path)
    parser.add_argument("selectors", metavar="TARGET/CLASS/METHOD", nargs="+")
    args = parser.parse_args()
    selected = set(args.selectors)
    if len(selected) != len(args.selectors):
        parser.error("duplicate expected selector")
    for selector in selected:
        parts = selector.split("/")
        if len(parts) != 3 or not all(parts) or selector.endswith("()"):
            parser.error(f"expected TARGET/CLASS/METHOD without parentheses: {selector!r}")
    try:
        if args.result_bundle:
            payload = subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "tests",
                "--path", str(args.result_bundle),
            ])
        else:
            payload = args.tests_json.read_bytes()
        tests = check_results(json.loads(payload), selected)
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError) as error:
        print(f"Test result verification failed: {error}", file=sys.stderr)
        return 1
    print(f"Verified {len(tests)} selected tests passed:")
    print("\n".join(sorted(tests)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
