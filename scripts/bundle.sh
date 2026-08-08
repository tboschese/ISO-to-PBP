#!/bin/bash
#
# Builds ISO to PBP.app, with psxpackager embedded and everything signed.
#
#   ./scripts/bundle.sh                       # unsigned, for local runs
#   SIGN_IDENTITY="Developer ID Application: …" ./scripts/bundle.sh
#
# The vendored CLI is fetched from the release pinned in PSXPACKAGER_VERSION
# and checked against its SHA-256 rather than being committed: it is 15 MB of
# binary that git has no business storing, and the hash makes the download
# reproducible.

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"

APP_NAME="ISO to PBP"
BUNDLE_ID="com.thiagoboschese.iso-to-pbp"
VERSION="1.0.0"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
VENDOR="$ROOT/.vendor"

# shellcheck disable=SC1091
source "$ROOT/PSXPACKAGER_VERSION"

SIGN_IDENTITY="${SIGN_IDENTITY:-}"

step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() { printf '\033[31merror: %s\033[0m\n' "$1" >&2; exit 1; }

# ---------------------------------------------------------------- vendored CLI

step "Fetching psxpackager $RELEASE_TAG"

mkdir -p "$VENDOR"
TARBALL="$VENDOR/$ASSET_ARM64"

if [ ! -f "$TARBALL" ]; then
    curl -fsSL -o "$TARBALL" "$URL_ARM64" || fail "could not download $URL_ARM64"
fi

ACTUAL_SHA="$(shasum -a 256 "$TARBALL" | cut -d' ' -f1)"
[ "$ACTUAL_SHA" = "$SHA256_ARM64" ] || fail "checksum mismatch for $ASSET_ARM64
  expected $SHA256_ARM64
  actual   $ACTUAL_SHA"
echo "  checksum ok: $ACTUAL_SHA"

rm -rf "$VENDOR/extracted"
mkdir -p "$VENDOR/extracted"
tar -xzf "$TARBALL" -C "$VENDOR/extracted"

CLI_DIR="$(find "$VENDOR/extracted" -name psxpackager -type f -maxdepth 3 -exec dirname {} \; | head -1)"
[ -n "$CLI_DIR" ] || fail "psxpackager not found inside $ASSET_ARM64"
# The CLI resolves Resources/ relative to its own directory, not the working
# directory, and aborts with a .NET exception if it is missing.
[ -d "$CLI_DIR/Resources" ] || fail "the tarball has no Resources/ beside psxpackager"

# --------------------------------------------------------------------- compile

step "Compiling localizations"
"$ROOT/scripts/build-localizations.sh"

step "Building the app (release, arm64)"
swift build -c release --arch arm64
BUILD_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

# -------------------------------------------------------------------- assemble

step "Assembling $APP_NAME.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"

cp "$BUILD_DIR/ISOToPBP" "$APP/Contents/MacOS/ISOToPBP"

# SwiftPM emits one resource bundle per target; both carry the .lproj files.
for bundle in "$BUILD_DIR"/*.bundle; do
    [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done

cp "$CLI_DIR/psxpackager" "$APP/Contents/Resources/bin/psxpackager"
cp -R "$CLI_DIR/Resources" "$APP/Contents/Resources/bin/Resources"
chmod +x "$APP/Contents/Resources/bin/psxpackager"

# MIT, so redistribution needs only the notice to travel with the binary.
if [ -f "$CLI_DIR/README.md" ]; then
    cp "$CLI_DIR/README.md" "$APP/Contents/Resources/bin/PSXPackager-README.md"
fi
curl -fsSL -o "$APP/Contents/Resources/bin/PSXPackager-LICENSE" \
    "https://raw.githubusercontent.com/RupertAvery/PSXPackager/master/LICENSE" \
    || echo "  warning: could not fetch the PSXPackager LICENSE for the bundle"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key>
    <array><string>en</string><string>pt-BR</string></array>
    <key>CFBundleExecutable</key><string>ISOToPBP</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <!-- Lets Finder's Open With, a drop on the Dock icon, and \`open -a\` reach
         AppDelegate.application(_:open:). Viewer rather than Editor: the app
         reads these and writes a .pbp elsewhere, it never edits them. -->
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>PlayStation 1 disc image</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
                <string>public.data</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>cue</string><string>bin</string>
                <string>iso</string><string>img</string>
                <string>7z</string><string>zip</string>
                <string>rar</string><string>gz</string>
            </array>
        </dict>
    </array>
    <key>NSHumanReadableCopyright</key>
    <string>Bundles PSXPackager by RupertAvery, MIT licensed. Release $RELEASE_TAG.</string>
</dict>
</plist>
PLIST

echo "  psxpackager $RELEASE_TAG (reports $BINARY_REPORTED_VERSION)"

# ---------------------------------------------------------------------- signing

if [ -z "$SIGN_IDENTITY" ]; then
    step "Signing (ad-hoc)"
    # An unsigned arm64 binary is killed by the kernel on launch, so even a
    # local build has to be signed with something.
    codesign --force -s - "$APP/Contents/Resources/bin/psxpackager"
    codesign --force -s - "$APP"
    echo "  ad-hoc only — set SIGN_IDENTITY for a distributable build"
else
    step "Signing as $SIGN_IDENTITY"

    # Inside out. --deep is deprecated and signs nested code with the outer
    # entitlements, which is wrong here: only the CLI gets allow-jit.
    #
    # scripts/psxpackager.entitlements is intentionally bare — AMFI's plist
    # parser rejects a file with comments in it ("Failed to parse entitlements:
    # AMFIUnserializeXML"). Why it holds allow-jit and nothing else:
    #
    #   allow-jit                        required. Without it CoreCLR refuses
    #                                    to start: "Failed to create CoreCLR,
    #                                    HRESULT: 0x80004005".
    #   allow-unsigned-executable-memory not required, despite being the usual
    #                                    companion recommendation for .NET. A
    #                                    full 539 MB conversion passes without
    #                                    it, so shipping it would only widen
    #                                    the attack surface.
    #
    # Both measured against v1.6.3 on arm64. Re-check with
    # scripts/verify-entitlements.sh after bumping PSXPACKAGER_VERSION.
    codesign --force --options runtime --timestamp \
        --entitlements "$ROOT/scripts/psxpackager.entitlements" \
        -s "$SIGN_IDENTITY" \
        "$APP/Contents/Resources/bin/psxpackager"

    find "$APP/Contents/Resources" -name "*.bundle" -print0 | while IFS= read -r -d '' bundle; do
        codesign --force --options runtime --timestamp -s "$SIGN_IDENTITY" "$bundle"
    done

    codesign --force --options runtime --timestamp -s "$SIGN_IDENTITY" "$APP"
fi

# ----------------------------------------------------------------- verification

step "Verifying"

codesign --verify --strict --verbose=2 "$APP" 2>&1 | sed 's/^/  /'

CLI="$APP/Contents/Resources/bin/psxpackager"
if codesign -d --entitlements - --xml "$CLI" 2>/dev/null | grep -q "allow-jit"; then
    echo "  allow-jit present on psxpackager"
elif [ -n "$SIGN_IDENTITY" ]; then
    fail "psxpackager is missing com.apple.security.cs.allow-jit; .NET will not start"
fi

# The real check: does the embedded CLI actually run as signed?
if "$CLI" --version >/dev/null 2>&1; then
    echo "  embedded psxpackager runs: $("$CLI" --version 2>&1)"
else
    fail "the embedded psxpackager does not run as signed (exit $?)"
fi

step "Done"
echo "  $APP"
du -sh "$APP" | sed 's/^/  /'
echo
echo "  Next, for distribution:"
echo "    xcrun notarytool submit --keychain-profile <profile> --wait <zip of the app>"
echo "    xcrun stapler staple \"$APP\""
