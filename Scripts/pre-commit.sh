#!/bin/bash

# Pre-commit hook: formats the staged Swift files with the pinned SwiftFormat, lints the tree with the
# pinned SwiftLint, then runs the tests. Install once per clone:
#   ln -s ../../Scripts/pre-commit.sh .git/hooks/pre-commit

set -e
cd "$(git rev-parse --show-toplevel)"

# Everything the build, the tests and the linters read: deletions, fixtures and the rules themselves.
CHECKED="Package.swift Sources Tests .swiftformat .swiftlint.yml mise.toml"

# shellcheck disable=SC2086
if [ -z "$(git diff --cached --name-only -- $CHECKED)" ]; then
    exit 0
fi

# The checks below read the working tree, so it has to be the tree being committed: an unstaged edit
# or an untracked file would be checked but not committed, and there is no CI to notice later.
# Checked first, before anything is rewritten. Untracked files are asked for by name: a git config
# may hide them.
# shellcheck disable=SC2086
NOT_STAGED=$(git status --porcelain --untracked-files=all -- $CHECKED | grep -v '^[MADRC]  ' || true)
if [ -n "$NOT_STAGED" ]; then
    echo "Refusing: these differ from what is staged, so the checks would not check this commit:"
    echo "$NOT_STAGED"
    exit 1
fi

# Both tools are pinned in mise.toml so that this hook and the editor hooks apply the same rules.
if ! mise exec -- swiftformat --version &> /dev/null || ! mise exec -- swiftlint version &> /dev/null; then
    echo "Error: the pinned swiftformat or swiftlint is unavailable. From the repo root, run:"
    echo "  mise trust && mise install"
    exit 1
fi

STAGED_SWIFT_FILES=$(git diff --cached --name-only --diff-filter=ACMR -- '*.swift')

if [ -n "$STAGED_SWIFT_FILES" ]; then
    echo "Running SwiftFormat on staged files..."
    while IFS= read -r file; do
        mise exec -- swiftformat "$file" --config .swiftformat --quiet
        git add "$file"  # Re-stage formatted file
    done <<< "$STAGED_SWIFT_FILES"
fi

# The whole tree, not only the staged files: a commit may change the rules and no Swift file.
# --strict turns warnings into failures: there is no CI here to catch what a warning lets through.
echo "Running SwiftLint..."
mise exec -- swiftlint lint --strict --quiet --config .swiftlint.yml

echo "Running tests..."
swift test --quiet

exit 0
