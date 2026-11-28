#!/bin/bash
# PostToolUse hook: report SwiftLint violations after Edit/Write on Swift files
# Non-blocking (exit 0 always): reports only, does not prevent edits.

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

# Run SwiftLint on the single file with project config
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"  # config from the repo root, so it works from any cwd
OUTPUT=$(mise exec -- swiftlint lint "$FILE_PATH" --config "$ROOT/.swiftlint.yml" --quiet 2>/dev/null || true)

if [ -n "$OUTPUT" ]; then
    echo "SwiftLint violations in $(basename "$FILE_PATH"):"
    echo "$OUTPUT"
fi

exit 0
