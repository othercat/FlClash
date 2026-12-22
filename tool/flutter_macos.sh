#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
. "$root/tool/macos_build_env.sh"
flclash_macos_env "$root" flutter
# Native Go and Rust artifacts target the build host. Keep Flutter in sync.
if [[ ${1:-} == build && ${2:-} == macos ]]; then
  export FLUTTER_XCODE_ARCHS="${FLUTTER_XCODE_ARCHS:-$(uname -m)}"
  # Xcode 27 rejects the old 11.0 target, including third-party pod targets.
  if [[ -z ${FLUTTER_XCODE_MACOSX_DEPLOYMENT_TARGET:-} ]]; then
    sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
    minimum=$(/usr/bin/plutil -extract SupportedTargets.macosx.MinimumDeploymentTarget raw \
      -o - "$sdk/SDKSettings.plist" 2>/dev/null || true)
    if [[ $minimum =~ ^[0-9]+\.[0-9]+$ && ${minimum%%.*} -gt 11 ]]; then
      export FLUTTER_XCODE_MACOSX_DEPLOYMENT_TARGET="$minimum"
    fi
  fi
fi
exec flutter "$@"
