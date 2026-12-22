# Sourced by make, the Flutter launcher and both CocoaPods build phases.
# Keep all tool selection local to the build process.
flclash_macos_env() {
  local root="$1" phase="$2" cli="$HOME/my-opt-bin/bin" runtime go_bin
  local generated="$1/macos/Flutter/ephemeral/Flutter-Generated.xcconfig"
  if [[ -d "$cli" ]]; then
    export PATH="$cli:$PATH"
  fi
  if [[ -z ${FLUTTER_ROOT:-} ]]; then
    if [[ -x "$root/.fvm/flutter_sdk/bin/flutter" ]]; then
      FLUTTER_ROOT="$root/.fvm/flutter_sdk"
    elif [[ -f "$generated" ]]; then
      FLUTTER_ROOT=$(/usr/bin/sed -n 's/^FLUTTER_ROOT=//p' "$generated" | /usr/bin/head -1)
    fi
    if [[ ! -x "${FLUTTER_ROOT:-}/bin/flutter" && -f "$root/.dart_tool/package_config.json" &&
          -x "$HOME/CodexTools/assistant-bootstrap/python/bin/python3.11" ]]; then
      FLUTTER_ROOT=$("$HOME/CodexTools/assistant-bootstrap/python/bin/python3.11" -IB - "$root" <<'PY'
import json, pathlib, sys, urllib.parse
cfg = pathlib.Path(sys.argv[1]) / '.dart_tool/package_config.json'
uri = next((p['rootUri'] for p in json.loads(cfg.read_text())['packages'] if p['name'] == 'flutter'), '')
parsed = urllib.parse.urlparse(uri)
if parsed.scheme == 'file' and not parsed.netloc:
    sdk = pathlib.Path(urllib.parse.unquote(parsed.path))
    if sdk.parts[-2:] == ('packages', 'flutter'):
        print(sdk.parents[1])
PY
)
    fi
    if [[ ! -x "${FLUTTER_ROOT:-}/bin/flutter" ]]; then
      unset FLUTTER_ROOT
      if [[ -x "$HOME/fvm/default/bin/flutter" ]]; then
        FLUTTER_ROOT="$HOME/fvm/default"
      fi
    fi
  fi
  if [[ -n ${FLUTTER_ROOT:-} ]]; then
    [[ -x "$FLUTTER_ROOT/bin/flutter" && -x "$FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart" ]] ||
      { echo 'Invalid FLUTTER_ROOT. Select the project Flutter SDK.' >&2; return 1; }
    export FLUTTER_ROOT PATH="$FLUTTER_ROOT/bin:$PATH"
  elif ! command -v dart >/dev/null || ! command -v flutter >/dev/null; then
    echo 'Set FLUTTER_ROOT or select the project Flutter SDK with FVM.' >&2
    return 1
  fi
  if [[ "$phase" == go ]]; then
    go_bin=${FLCLASH_GO_BIN:-}
    if [[ -z "$go_bin" && -x "$HOME/.local/bin/runtime-assistant" ]]; then
      runtime=$("$HOME/.local/bin/runtime-assistant" --project "$root/core" inspect go) || {
        echo 'Cannot resolve the Go toolchain for core/go.mod.' >&2; return 1;
      }
      go_bin=$(printf '%s' "$runtime" | /usr/bin/plutil -extract runtime raw -o - -)
    fi
    if [[ -n "$go_bin" ]]; then
      [[ "$go_bin" == /*/go && -x "$go_bin" ]] ||
        { echo 'Expected an absolute executable path to go.' >&2; return 1; }
      export PATH="${go_bin%/*}:$PATH"
    fi
    command -v go >/dev/null || { echo 'Missing Go for core/go.mod.' >&2; return 1; }
  elif [[ "$phase" == rust ]]; then
    if ! command -v rustup >/dev/null && [[ -x "$HOME/.cargo/bin/rustup" ]]; then
      export PATH="$HOME/.cargo/bin:$PATH"
    fi
    command -v rustup >/dev/null || { echo 'Missing rustup for rust_api.' >&2; return 1; }
  fi
}
