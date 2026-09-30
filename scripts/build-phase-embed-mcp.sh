#!/bin/bash
# Xcode Run Script phase: builds markdownpro-mcp and puts it inside the app,
# signed with the app's identity. Xcode signs the app bundle, not extra
# executables in Contents/MacOS, so this phase signs it itself.
set -euo pipefail

package="${SRCROOT}/mcp-server"
destination="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}/markdownpro-mcp"

# Xcode exports SDKROOT, CC, LD and friends for the app target; SwiftPM
# picks them up and builds for the wrong target or fails. Start clean.
/usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  DEVELOPER_DIR="${DEVELOPER_DIR}" \
  xcrun swift build -c release --package-path "$package" ${MCP_SWIFT_BUILD_FLAGS:-}

bin_dir="$(/usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin" DEVELOPER_DIR="${DEVELOPER_DIR}" \
  xcrun swift build -c release --package-path "$package" ${MCP_SWIFT_BUILD_FLAGS:-} --show-bin-path)"

cp -f "${bin_dir}/markdownpro-mcp" "$destination"

identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[ -n "$identity" ] || identity="-"
# Notarization needs a secure timestamp; ad-hoc and dev signing must not wait on the network.
timestamp="--timestamp=none"
if [ "$CONFIGURATION" = "Release" ] && [ "$identity" != "-" ]; then timestamp="--timestamp"; fi
codesign --force --options runtime --identifier com.markdownpro.mcp "$timestamp" --sign "$identity" "$destination"
