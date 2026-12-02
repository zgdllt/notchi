#!/usr/bin/env bash
set -euo pipefail

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

if [[ "${1:-}" == "--toolchain" ]]; then
    xcodebuild -version || fail "Select a full Xcode with the macOS 27.3 SDK or newer."
    xcrun --sdk macosx swiftc -typecheck - <<'SWIFT' || fail "The selected macOS SDK cannot build the native island."
#if canImport(ActivityKit, _version: 313.3.7)
import ActivityKit
@available(macOS 27.3, *)
struct NotchiReleaseProbe: ActivityAttributes {
    struct ContentState: Codable, Hashable {}
}
#else
#error("The SDK does not expose macOS ActivityKit.")
#endif
SWIFT
    xcrun --find appintentsmetadataprocessor >/dev/null || fail "Xcode's App Intents metadata processor is missing."
    exit 0
fi

allow_local_signing=false
if [[ "${1:-}" == "--local" ]]; then
    allow_local_signing=true
    shift
fi
app="${1:?Usage: bash scripts/verify-dual-mode.sh --toolchain | [--local] <Notchi.app>}"
widget="$app/Contents/PlugIns/NotchiIslandWidget.appex"
app_plist="$app/Contents/Info.plist"
widget_plist="$widget/Contents/Info.plist"

[[ "$(plutil -extract NSSupportsLiveActivities raw "$app_plist")" == true ]] ||
    fail "Notchi does not declare macOS Live Activities."
[[ "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$widget_plist")" == com.apple.widgetkit-extension ]] ||
    fail "The Notchi WidgetKit extension is missing."

for bundle in "$app" "$widget"; do
    executable="$(plutil -extract CFBundleExecutable raw "$bundle/Contents/Info.plist")"
    for arch in arm64 x86_64; do
        xcrun lipo -verify_arch "$arch" "$bundle/Contents/MacOS/$executable" ||
            fail "$bundle is missing the $arch slice."
    done
    metadata="$bundle/Contents/Resources/Metadata.appintents"
    [[ -s "$metadata/extract.actionsdata" ]] ||
        fail "Missing App Intents metadata in $bundle."
done

codesign --verify --deep --strict "$app"
if ! "$allow_local_signing"; then
    signing_team() {
        codesign -dv --verbose=4 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'
    }
    team="$(signing_team "$app")"
    [[ -n "$team" && "$team" != "not set" && "$(signing_team "$widget")" == "$team" ]] ||
        fail "App Intents require the app and widget to be signed with the same Apple Team ID (use --local for ad-hoc builds)."
fi
printf 'Verified universal Notchi app and native island extension with App Intents metadata.\n'
