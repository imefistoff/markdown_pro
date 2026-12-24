#!/bin/bash
# Builds the release app from a clean main and installs it as the only release
# copy on this Mac: /Applications/MarkdownPro.app. For this Mac only; a build to
# share goes through scripts/release.sh.
#
# Quits the running release app and opens the new one. Board data is untouched.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target="/Applications/MarkdownPro.app"
derived="${repo_root}/build/install-release"
cd "$repo_root"

git diff --quiet HEAD -- MarkdownPro Core mcp-server MarkdownPro.xcodeproj Config \
  || { echo "The app's source has uncommitted changes" >&2; exit 1; }
git merge-base --is-ancestor origin/main HEAD && [ -z "$(git diff origin/main HEAD -- MarkdownPro Core mcp-server MarkdownPro.xcodeproj Config)" ] \
  || { echo "The app's source differs from origin/main" >&2; exit 1; }

# Always start empty: an incremental Release build can lose the release stamp,
# and an app without it opens the dev board.
rm -rf "$derived"
trap 'rm -rf "$derived" "$target.new"' EXIT

# A stable signature keeps macOS from asking for passwords after every install.
signing=()
if [ ! -f Config/Signing.local.xcconfig ]; then
  team="$(security find-certificate -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
    | awk -F' = ' '/organizationalUnitName/ {print $2}' || true)"
  [ -z "$team" ] || signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$team")
fi

xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro -configuration Release \
  -derivedDataPath "$derived" ${signing[@]+"${signing[@]}"} build | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

app="${derived}/Build/Products/Release/MarkdownPro.app"
codesign --verify --deep --strict "$app"
[ "$(plutil -extract MarkdownProFlavor raw "$app/Contents/Info.plist")" = "release" ] \
  || { echo "The build is not stamped as a release; nothing was installed" >&2; exit 1; }
rm -rf "$target.new"
ditto "$app" "$target.new"

# A normal quit, so the app finishes its last sync.
osascript -l JavaScript >/dev/null <<'JS'
ObjC.import("AppKit")
const running = () => $.NSRunningApplication.runningApplicationsWithBundleIdentifier("com.markdownpro.app").js
running().forEach(app => app.terminate)
for (let i = 0; i < 60 && running().length; i++) delay(0.5)
if (running().length) throw new Error("MarkdownPro is still open")
JS

rm -rf "$target"
mv "$target.new" "$target"
open "$target"
echo "Installed: $target, $(plutil -extract MarkdownProBuildLabel raw "$target/Contents/Info.plist")"
