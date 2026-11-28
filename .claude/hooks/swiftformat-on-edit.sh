#!/bin/bash
# PostToolUse hook: auto-format Swift files after Edit/Write

INPUT=$(cat)
FILE_PATH=$(echo "$INPUT" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    ti = data.get("tool_input", data)
    print(ti.get("file_path", ""))
except:
    pass
' 2>/dev/null || echo "")

if [ -z "$FILE_PATH" ]; then
    exit 0
fi

if [[ "$FILE_PATH" != *.swift ]]; then
    exit 0
fi

# Config from the repo root, so the hook still formats when the agent's cwd is a subdirectory.
# unusedArguments and redundantSelf rewrite signatures on half-finished edits (a param added in one
# edit, assigned in the next); the pre-commit hook still runs the full rule set. Keep the config's
# own --disable list here too, in case the CLI list replaces it.
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
mise exec -- swiftformat "$FILE_PATH" --config "$ROOT/.swiftformat" \
    --disable wrapMultilineStatementBraces,numberFormatting,unusedArguments,redundantSelf 2>/dev/null || true
exit 0
