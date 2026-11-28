#!/bin/bash

# Pre-commit hook: formats the staged Swift files with the pinned SwiftFormat, lints them with the
# pinned SwiftLint, then runs the tests. Install once per clone:
#   ln -s ../../Scripts/pre-commit.sh .git/hooks/pre-commit

set -e
cd "$(git rev-parse --show-toplevel)"

STAGED_SWIFT_FILES=$(git diff --cached --name-only --diff-filter=ACMR | grep '\.swift$' || true)

if [ -z "$STAGED_SWIFT_FILES" ]; then
    exit 0
fi

# Both tools are pinned in mise.toml so that this hook, the editor hooks and any CI apply the same rules.
if ! mise exec -- swiftformat --version &> /dev/null || ! mise exec -- swiftlint version &> /dev/null; then
    echo "Error: the pinned swiftformat or swiftlint is unavailable. From the repo root, run:"
    echo "  mise trust && mise install"
    exit 1
fi

echo "Running SwiftFormat on staged files..."

while IFS= read -r file; do
    # Re-staging a partially staged file would sweep its unstaged hunks into the commit.
    if ! git diff --quiet -- "$file"; then
        echo "Refusing: $file has unstaged changes. Stage or set them aside first."
        exit 1
    fi
    mise exec -- swiftformat "$file" --config .swiftformat --quiet
    git add "$file"  # Re-stage formatted file
done <<< "$STAGED_SWIFT_FILES"

echo "Running SwiftLint on staged files..."

# --strict turns warnings into failures: there is no CI here to catch what a warning lets through.
echo "$STAGED_SWIFT_FILES" | tr '\n' '\0' | \
    xargs -0 mise exec -- swiftlint lint --strict --quiet --config .swiftlint.yml

# Nothing else runs the tests: there is no CI.
echo "Running tests..."
swift test --quiet

exit 0
