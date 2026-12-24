#!/usr/bin/env python3
"""Fail unless the `release` environment is set up to protect the signing secrets.

GitHub makes an environment that doesn't exist, without any rules, as soon as a workflow
names it. So the release workflow looks at the rules before it goes near that job.

Usage: check-release-environment.py environment.json branches.json
The files hold GitHub's answers for environments/release and for its
deployment-branch-policies.
"""

import json
import pathlib
import sys


def problems(environment: dict, branches: dict) -> list[str]:
    found = []
    rules = environment.get("protection_rules") or []
    if not any(rule.get("type") == "required_reviewers" and rule.get("reviewers") for rule in rules):
        found.append("has no required reviewer")
    # Missing counts as allowed.
    if environment.get("can_admins_bypass") is not False:
        found.append("lets administrators bypass its rules")
    policy = environment.get("deployment_branch_policy") or {}
    allowed = [(entry.get("type"), entry.get("name")) for entry in branches.get("branch_policies") or []]
    if policy.get("custom_branch_policies") is not True or allowed != [("branch", "main")]:
        found.append(f"must be limited to the branch main, found {allowed}")
    return found


def main() -> int:
    environment, branches = (json.loads(pathlib.Path(path).read_text()) for path in sys.argv[1:3])
    found = problems(environment, branches)
    for problem in found:
        print(f"::error::The release environment {problem}. See Settings, Environments.")
    if not found:
        print("The release environment needs an approval and takes nothing but main.")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
