#!/bin/bash
# Builds, signs (Developer ID), notarizes and packages a release.
# Run on the Mac that holds the paid account's Developer ID certificate.
#
# Needs: HEAD exactly on a v* tag, a clean tree, Signing.local.xcconfig with
# the paid team, and a notarytool keychain profile:
#   xcrun notarytool store-credentials markdownpro-notary --apple-id … --team-id …
# UNIVERSAL=1 builds arm64 + x86_64.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
profile="${NOTARY_PROFILE:-markdownpro-notary}"
cd "$repo_root"

tag="$(git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null)" \
  || { echo "HEAD is not on a v* tag" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "working tree is not clean" >&2; exit 1; }
version="${tag#v}"

out="${repo_root}/build/release"
rm -rf "$out"; mkdir -p "$out"

arch_flags=()
mcp_flags=""
if [ "${UNIVERSAL:-0}" = "1" ]; then
  arch_flags=(ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO)
  mcp_flags="--arch arm64 --arch x86_64"
fi

MCP_SWIFT_BUILD_FLAGS="$mcp_flags" xcodebuild -project MarkdownPro.xcodeproj -scheme MarkdownPro \
  -configuration Release -archivePath "$out/MarkdownPro.xcarchive" \
  CODE_SIGN_IDENTITY="Developer ID Application" ${arch_flags[@]+"${arch_flags[@]}"} archive

xcodebuild -exportArchive -archivePath "$out/MarkdownPro.xcarchive" \
  -exportOptionsPlist Config/ExportOptions.plist -exportPath "$out/export"

dmg="$out/MarkdownPro-${version}.dmg"
hdiutil create -volname "MarkdownPro ${version}" -srcfolder "$out/export/MarkdownPro.app" -ov -format UDZO "$dmg"
codesign --sign "Developer ID Application" --timestamp "$dmg"

xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature -v "$dmg"

echo "Release: $dmg"
