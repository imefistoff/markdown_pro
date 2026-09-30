#!/bin/bash
# Xcode Run Script phase: writes flavor, version and build label into the
# built Info.plist. The source plist is generated, so nothing in git changes.
set -euo pipefail

plist="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
buddy=/usr/libexec/PlistBuddy
git_in_repo() { git -C "$SRCROOT" "$@" 2>/dev/null; }

set_key() {  # key type value
  "$buddy" -c "Set :$1 $3" "$plist" 2>/dev/null || "$buddy" -c "Add :$1 $2 $3" "$plist"
}

tag="$(git_in_repo describe --tags --abbrev=0 --match 'v[0-9]*' || true)"
version="${tag#v}"
[ -n "$version" ] || version="0.0.0"
build="$(git_in_repo rev-list --count HEAD || echo 0)"
hash="$(git_in_repo rev-parse --short HEAD || echo unknown)"
dirty=""
[ -z "$(git_in_repo status --porcelain || true)" ] || dirty="+dirty"

flavor="${MARKDOWNPRO_FLAVOR:-dev}"
if [ "$flavor" = "release" ]; then
  label="${version} (${build})"
else
  IFS=. read -r major minor _ <<< "$version"
  label="${major}.$(( ${minor:-0} + 1 )).0-dev · ${hash}${dirty}"
  set_key CFBundleName string "MarkdownPro Dev"
  set_key CFBundleDisplayName string "MarkdownPro Dev"
fi

set_key MarkdownProFlavor string "$flavor"
set_key CFBundleShortVersionString string "$version"
set_key CFBundleVersion string "$build"
set_key MarkdownProBuildLabel string "$label"
