#!/bin/bash
# PostToolUse hook: formats a Swift file the agent just edited, then reports its SwiftLint violations.
# Never blocks an edit (always exits 0); the pre-commit hook and CI are the gates.

FILE_PATH=$(python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    print(data.get("tool_input", data).get("file_path", ""))
except Exception:
    pass
' 2>/dev/null)

[[ "$FILE_PATH" == *.swift ]] || exit 0

# Configs from the repo root, so the hook works when the agent's cwd is a subdirectory.
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

# unusedArguments and redundantSelf rewrite signatures on half-finished edits (a parameter added in one
# edit, used in the next); the pre-commit hook still runs them. The config's own --disable list still applies.
mise exec -- swiftformat "$FILE_PATH" --config "$ROOT/.swiftformat" --disable unusedArguments,redundantSelf 2>/dev/null

OUTPUT=$(mise exec -- swiftlint lint "$FILE_PATH" --config "$ROOT/.swiftlint.yml" --quiet 2>/dev/null)
if [ -n "$OUTPUT" ]; then
    echo "SwiftLint violations in $(basename "$FILE_PATH"):"
    echo "$OUTPUT"
fi
exit 0
