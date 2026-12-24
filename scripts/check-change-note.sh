#!/usr/bin/env bash
# Asks a pull request for a new note in .changes/. Dependabot adds none, so its updates of
# what CI uses pass without one: every file they change is under .github/.
#
# BASE_SHA is the commit the pull request starts from, AUTHOR the account that opened it.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

: "${BASE_SHA:?}" "${AUTHOR:?}"
range="$BASE_SHA...HEAD"

added=$(git diff --name-only --diff-filter=A "$range" -- .changes/)
if grep -qvE '(^|README\.md)$' <<<"$added"; then exit 0; fi

# No person can have a name with brackets in it. Someone else can push to Dependabot's
# branch, so its files count too, and a moved file counts at both places.
if [ "$AUTHOR" = "dependabot[bot]" ]; then
    changed=$(git diff --name-only --no-renames "$range")
    if [ -n "$changed" ] && ! grep -qv '^\.github/' <<<"$changed"; then
        echo "Only updates what CI uses, so it needs no change note."
        exit 0
    fi
fi

echo "::error::Add a short note under .changes/ (see .changes/README.md), or label the PR skip-change-note."
exit 1
