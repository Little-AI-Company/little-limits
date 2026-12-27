#!/bin/bash
set -euo pipefail

repository_directory="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repository_directory"
output_directory="${OUTPUT_DIRECTORY:-$repository_directory/dist}"
version="${VERSION:-$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)}"
build_number="${BUILD_NUMBER:-$(plutil -extract CFBundleVersion raw Resources/Info.plist)}"
universal="${UNIVERSAL:-0}"
signing_identity="${CODE_SIGN_IDENTITY:-}"
if [[ -z "$signing_identity" && -f .local-signing-identity ]]; then
    IFS= read -r signing_identity < .local-signing-identity || [[ -n "$signing_identity" ]]
fi
signing_identity="${signing_identity:--}"
distribution="${DISTRIBUTION:-0}"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$build_number" =~ ^[1-9][0-9]*$ ]]; then
    printf 'VERSION must contain three numeric components; BUILD_NUMBER must be a positive integer.\n' >&2
    exit 1
fi
if [[ "$universal" != 0 && "$universal" != 1 ]]; then
    printf 'UNIVERSAL must be 0 or 1.\n' >&2
    exit 1
fi
if [[ "$distribution" != 0 && "$distribution" != 1 ]]; then
    printf 'DISTRIBUTION must be 0 or 1.\n' >&2
    exit 1
fi
if [[ "$distribution" == 1 ]]; then
    identity_name="$(security find-identity -v -p codesigning | awk -v identity="$signing_identity" \
        '$2 == identity { line = $0; sub(/^[^"]*"/, "", line); sub(/"$/, "", line); print line }')"
    identity_name="${identity_name:-$signing_identity}"
    if [[ "$identity_name" != 'Developer ID Application:'* ]]; then
        printf 'DISTRIBUTION=1 requires a Developer ID Application signing identity.\n' >&2
        exit 1
    fi
    release_team="${RELEASE_TEAM_ID:-9FL5S77YVH}"
    if [[ "$identity_name" != *"($release_team)" ]]; then
        printf 'DISTRIBUTION=1 requires the Developer ID certificate of team %s.\n' "$release_team" >&2
        exit 1
    fi
fi

build_arguments=(-c release)
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
build_arguments+=(-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$sdk_version")
if [[ "$universal" == 1 ]]; then
    build_arguments+=(--arch arm64 --arch x86_64)
fi
swift build "${build_arguments[@]}"
binary_directory="$(swift build "${build_arguments[@]}" --show-bin-path)"
create_icon_if_outdated() {
    local master="$1" small_master="$2" output_icon="$3"
    if [[ ! -f "$output_icon" || "$master" -nt "$output_icon" || "$small_master" -nt "$output_icon" ]]; then
        scripts/create_app_icon.sh "$master" "$small_master" "$output_icon"
    fi
}
create_icon_if_outdated assets/branding/app-icon/night.png assets/branding/app-icon/night-small.png Resources/AppIconNight.icns

mkdir -p "$output_directory"
temporary_directory="$(mktemp -d "$output_directory/.package.XXXXXX")"
trap 'rm -rf "$temporary_directory"' EXIT
application="$temporary_directory/Little Limits.app"
mkdir -p "$application/Contents/MacOS" "$application/Contents/Helpers" "$application/Contents/Resources"
install -m 755 "$binary_directory/AIUsageStats" "$application/Contents/MacOS/AIUsageStats"
install -m 755 "$binary_directory/UsageCapture" "$application/Contents/MacOS/UsageCapture"
install -m 755 "$binary_directory/little-limits" "$application/Contents/Helpers/little-limits"
cp Resources/Info.plist "$application/Contents/Info.plist"
bundle_identifier="$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)"
if [[ "$distribution" != 1 ]]; then
    bundle_identifier="${bundle_identifier%.dev}.dev"
fi
xcrun actool "$repository_directory/Resources/AppIcon.icon" --compile "$application/Contents/Resources" \
    --output-partial-info-plist "$temporary_directory/AppIcon.plist" --app-icon AppIcon --include-all-app-icons \
    --target-device mac --minimum-deployment-target 14.0 --platform macosx >/dev/null
cp Resources/AppIconNight.icns "$application/Contents/Resources/"
cp LICENSE "$application/Contents/Resources/LICENSE.txt"
cp -R "$binary_directory/AIUsageStats_AIUsageStats.bundle" "$application/Contents/Resources/AIUsageStats_AIUsageStats.bundle"
plutil -replace CFBundleIdentifier -string "$bundle_identifier" "$application/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$version" "$application/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$build_number" "$application/Contents/Info.plist"
plutil -lint "$application/Contents/Info.plist"
signing_arguments=(--force --sign "$signing_identity")
if [[ "$distribution" == 1 ]]; then
    signing_arguments+=(--options runtime --timestamp)
else
    signing_arguments+=(--timestamp=none)
fi
codesign "${signing_arguments[@]}" "$application/Contents/MacOS/UsageCapture"
codesign "${signing_arguments[@]}" "$application/Contents/Helpers/little-limits"
codesign "${signing_arguments[@]}" "$application"
codesign --verify --deep --strict --verbose=2 "$application"
if [[ "$distribution" == 1 && -n "${NOTARY_PROFILE:-}" ]]; then
    submission_archive="$temporary_directory/notarization.zip"
    ditto -c -k --keepParent "$application" "$submission_archive"
    xcrun notarytool submit "$submission_archive" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$application"
    xcrun stapler validate "$application"
    spctl --assess --type execute --verbose=2 "$application"
fi

destination="$output_directory/Little Limits.app"
if [[ -e "$destination" ]]; then
    rm -rf "$destination"
fi
mv "$application" "$destination"
archive="$output_directory/Little-Limits-$version.zip"
ditto -c -k --keepParent "$destination" "$archive"
printf 'Packaged %s\nArchive: %s\n' "$destination" "$archive"
if [[ "$distribution" != 1 ]]; then
    printf 'Local development build only. This archive is not a notarized public release.\n'
elif [[ -z "${NOTARY_PROFILE:-}" ]]; then
    printf 'Developer ID signed with hardened runtime, not yet notarized. Notarize through Xcode with scripts/create_xcode_archive.sh (see docs/RELEASING.md) or set NOTARY_PROFILE.\n'
fi
if [[ "$signing_identity" == - ]]; then
    printf 'Ad hoc signing changes Keychain identity when code changes. Set CODE_SIGN_IDENTITY or .local-signing-identity for stable local access.\n'
fi
