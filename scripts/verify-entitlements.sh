#!/bin/bash
#
# Determines, empirically, which hardened-runtime entitlements psxpackager
# actually needs — rather than copying the pair usually recommended for .NET.
#
#   ./scripts/verify-entitlements.sh <signing-identity> [path/to/test.cue]
#
# Re-run this after bumping PSXPACKAGER_VERSION. The answer is a property of
# the .NET runtime version inside that release, not of this app.

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"

IDENTITY="${1:-}"
TEST_INPUT="${2:-}"
[ -n "$IDENTITY" ] || { echo "usage: $0 <signing-identity> [test.cue]" >&2; exit 1; }

# shellcheck disable=SC1091
source "$ROOT/PSXPACKAGER_VERSION"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> Fetching psxpackager $RELEASE_TAG"
curl -fsSL -o "$WORK/cli.tar.gz" "$URL_ARM64"
[ "$(shasum -a 256 "$WORK/cli.tar.gz" | cut -d' ' -f1)" = "$SHA256_ARM64" ] \
    || { echo "checksum mismatch" >&2; exit 1; }
mkdir -p "$WORK/extracted"
tar -xzf "$WORK/cli.tar.gz" -C "$WORK/extracted"
SOURCE_DIR="$(find "$WORK/extracted" -name psxpackager -type f -maxdepth 3 -exec dirname {} \; | head -1)"

entitlements_file() {
    local path="$WORK/$1.plist"
    {
        echo '<?xml version="1.0" encoding="UTF-8"?>'
        echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
        echo '<plist version="1.0"><dict>'
        shift
        for key in "$@"; do echo "  <key>$key</key><true/>"; done
        echo '</dict></plist>'
    } > "$path"
    echo "$path"
}

printf '\n%-24s %-12s %s\n' "ENTITLEMENTS" "--version" "REAL CONVERSION"
printf -- '------------------------------------------------------------\n'

run_case() {
    local label="$1"; shift
    local plist; plist="$(entitlements_file "$label" "$@")"
    local dir="$WORK/case-$label"

    cp -R "$SOURCE_DIR" "$dir"
    codesign --force --options runtime --entitlements "$plist" -s "$IDENTITY" "$dir/psxpackager" 2>/dev/null

    local version_result="fail"
    "$dir/psxpackager" --version >/dev/null 2>&1 && version_result="ok"

    local convert_result="skipped"
    if [ -n "$TEST_INPUT" ]; then
        local out="$WORK/out-$label"
        mkdir -p "$out"
        if "$dir/psxpackager" -i "$TEST_INPUT" -o "$out" -l 5 -x -v 4 >/dev/null 2>&1 \
           && [ -n "$(find "$out" -name '*.pbp' -print -quit)" ]; then
            convert_result="ok"
        else
            convert_result="fail"
        fi
    fi

    printf '%-24s %-12s %s\n' "$label" "$version_result" "$convert_result"
}

run_case none
run_case jit  com.apple.security.cs.allow-jit
run_case jit+unsigned-memory \
    com.apple.security.cs.allow-jit \
    com.apple.security.cs.allow-unsigned-executable-memory

cat <<'NOTE'

Read this as: the narrowest row that passes both columns is the entitlement set
to ship. Anything wider is attack surface bought for nothing.

Measured for v1.6.3 on macOS 26 / arm64: "none" fails outright with
"Failed to create CoreCLR, HRESULT: 0x80004005"; allow-jit alone passes a full
conversion. scripts/psxpackager.entitlements ships allow-jit only.
NOTE
