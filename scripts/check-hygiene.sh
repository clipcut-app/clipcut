#!/usr/bin/env bash
# Keeps local assistant configuration and links to private planning material
# out of the public repository.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

status=0

forbidden_paths='(^|/)(CLAUDE\.md|CLAUDE\.local\.md|AGENTS\.md|\.claude/|\.cursor/|internal/|plans?/|research/)'
if matches=$(git ls-files | grep -E "$forbidden_paths"); then
    echo "$matches" | while read -r path; do echo "::error file=$path::This path must not be committed."; done
    status=1
fi

forbidden_text='claude\.ai/(artifact|code/project)|/mnt/project-files|clipcut-internal'
if matches=$(git grep -nIE "$forbidden_text" -- ':!scripts/check-hygiene.sh'); then
    echo "$matches" | while IFS=: read -r path line _; do
        echo "::error file=$path,line=$line::Link to private material."
    done
    status=1
fi

# Scripts that build the app copy files with tools that follow links.
if links=$(git ls-files --stage | grep '^120000 '); then
    echo "$links" | while read -r _ _ _ path; do echo "::error file=$path::Links must not be committed."; done
    status=1
fi

if [ "$status" -eq 0 ]; then echo "No local assistant files, private links or file links found."; fi
exit "$status"
