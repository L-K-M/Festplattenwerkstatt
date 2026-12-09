#!/bin/bash
# Create a local, signed download artifact. This script never publishes a release.
set -euo pipefail

if [[ $# != 4 ]]; then
    printf 'Usage: %s NEW_OUTPUT_DIRECTORY DEVELOPER_ID_SHA1 TEAM_ID NOTARY_PROFILE\n' "$0" >&2
    exit 64
fi

output=$1
identity=$2
team=$3
profile=$4
if [[ "$output" != /* || -e "$output" || -L "$output" || ! "$identity" =~ ^[A-Fa-f0-9]{40}$ || ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
    printf 'Choose a new absolute output directory, a Developer ID SHA-1 and a valid team ID.\n' >&2
    exit 64
fi
identity=$(printf '%s' "$identity" | tr '[:lower:]' '[:upper:]')
if ! security find-identity -v -p codesigning | grep -E " $identity \"Developer ID Application:" >/dev/null; then
    printf 'The requested Developer ID Application identity is unavailable.\n' >&2
    exit 1
fi
xcrun notarytool history --keychain-profile "$profile" --output-format json >/dev/null
mkdir -m 700 "$output"
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -scheme Festplattenwerkstatt -configuration Release \
    -derivedDataPath "$output/DerivedData" CODE_SIGN_STYLE=Manual \
    DEVELOPMENT_TEAM="$team" CODE_SIGN_IDENTITY="$identity" build
app="$output/DerivedData/Build/Products/Release/Festplattenwerkstatt.app"
codesign --verify --deep --strict --verbose=2 "$app"
metadata=$(codesign -dvv "$app" 2>&1)
printf '%s\n' "$metadata" | grep -x "TeamIdentifier=$team"
printf '%s\n' "$metadata" | grep -E '^Authority=Developer ID Application:'
ditto -c -k --keepParent "$app" "$output/NotarizationSubmission.zip"
xcrun notarytool submit "$output/NotarizationSubmission.zip" \
    --keychain-profile "$profile" --wait --timeout 10m
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
ditto -c -k --keepParent "$app" "$output/Festplattenwerkstatt.zip"
(cd "$output" && shasum -a 256 Festplattenwerkstatt.zip > Festplattenwerkstatt.zip.sha256)
