#!/bin/bash
# Builds the dev app and installs it at a fixed path, so markdownpro-dev is
# registered once and stays valid across rebuilds.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
derived="${repo_root}/build/dev"
target="${HOME}/Applications/MarkdownPro Dev.app"

xcodebuild -project "${repo_root}/MarkdownPro.xcodeproj" -scheme MarkdownPro \
  -configuration Debug -derivedDataPath "$derived" build | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

osascript -e 'tell application id "com.markdownpro.app.dev" to quit' 2>/dev/null || true
mkdir -p "${HOME}/Applications"
rm -rf "$target"
ditto "${derived}/Build/Products/Debug/MarkdownPro.app" "$target"

echo "Installed: $target"
echo "Register once:"
echo "  claude mcp add -s user markdownpro-dev -- \"$target/Contents/MacOS/markdownpro-mcp\""
