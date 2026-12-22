#!/bin/sh
set -eu

APP_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
APP_CONFIGURATION="${BUILD_CONFIGURATION:-release}"
case "$APP_CONFIGURATION" in debug|release) ;; *) echo 'BUILD_CONFIGURATION must be debug or release' >&2; exit 1 ;; esac

swift build --package-path "$APP_ROOT" --configuration "$APP_CONFIGURATION"
APP_BIN_PATH="$(swift build --package-path "$APP_ROOT" --configuration "$APP_CONFIGURATION" --show-bin-path)"
mkdir -p "$APP_ROOT/dist"
BUILD_DIR="$(mktemp -d "$APP_ROOT/dist/.bundle-XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT
APP_BUNDLE="$BUILD_DIR/CompScope.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$APP_BIN_PATH/ComposeInspectLauncher" "$APP_BUNDLE/Contents/MacOS/CompScope"
cp "$APP_ROOT/Configuration/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$APP_ROOT/Configuration/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp -R "$APP_BIN_PATH/ComposeInspect_ComposeInspectCore.bundle" "$APP_BIN_PATH/SwiftProtobuf_SwiftProtobuf.bundle" "$APP_BUNDLE/Contents/Resources/"
TEAM=ATGRERF43Y
security find-identity -v -p codesigning |
    awk '/"Apple Development: .*"$/ {print $2}' > "$BUILD_DIR/identities"
security find-certificate -a -c 'Apple Development:' -p |
    awk -v dir="$BUILD_DIR" '/BEGIN CERTIFICATE/ {file=dir "/" ++n ".pem"} file {print > file} /END CERTIFICATE/ {close(file); file=""}'
identity=
for cert in "$BUILD_DIR"/*.pem; do
    [ -f "$cert" ] || continue
    openssl x509 -in "$cert" -noout -subject -nameopt multiline |
        grep -Eq "organizationalUnitName *= $TEAM$" || continue
    fingerprint=$(openssl x509 -in "$cert" -noout -sha1 -fingerprint | cut -d= -f2 | tr -d :)
    if grep -Fxq "$fingerprint" "$BUILD_DIR/identities"; then
        identity=$fingerprint
        break
    fi
done
[ -n "$identity" ] || { echo "Missing Apple Development identity for $TEAM" >&2; exit 1; }
codesign --force --options runtime --sign "$identity" "$APP_BUNDLE"
codesign --verify --deep --strict --all-architectures "$APP_BUNDLE"
codesign -dvv "$APP_BUNDLE" 2>&1 | grep -Fx "TeamIdentifier=$TEAM"
if [ -e "$APP_ROOT/dist/CompScope.app" ]; then
    mv "$APP_ROOT/dist/CompScope.app" "$BUILD_DIR/previous.app"
fi
if ! mv "$APP_BUNDLE" "$APP_ROOT/dist/CompScope.app"; then
    if [ -e "$BUILD_DIR/previous.app" ]; then mv "$BUILD_DIR/previous.app" "$APP_ROOT/dist/CompScope.app"; fi
    exit 1
fi
printf '\nBuilt: %s\n' "$APP_ROOT/dist/CompScope.app"
