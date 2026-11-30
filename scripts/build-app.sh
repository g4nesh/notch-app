#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
root="$PWD"
case "${1:-}" in
    "") architectures=() ;;
    --universal) architectures=(arm64 x86_64) ;;
    *) echo "Usage: $0 [--universal]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    echo "Usage: $0 [--universal]" >&2
    exit 2
fi

# Keep the compiler's module cache beside the SwiftPM build products.
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$root/.build/ModuleCache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$CLANG_MODULE_CACHE_PATH}"
mkdir -p "$root/dist" "$CLANG_MODULE_CACHE_PATH"
staging=$(mktemp -d "$root/dist/.turnbell-build.XXXXXX")
app="$staging/Notch.app"
output="$root/dist/Notch.app"
publish_lock="$root/dist/.turnbell-publish.lock"
lock_held=false
cleanup() {
    if [[ -d "$staging/previous.app" && ! -e "$output" ]]; then
        mv "$staging/previous.app" "$output"
    fi
    if [[ "$lock_held" == true ]]; then rm -f "$publish_lock"; fi
    rm -rf "$staging"
}
trap cleanup EXIT

mkdir -p "$app/Contents/"{MacOS,Helpers,Resources}
cp Resources/Info.plist "$app/Contents/Info.plist"
cp -R Integrations/Chrome "$app/Contents/Resources/YouTube"
/usr/bin/plutil -lint "$app/Contents/Info.plist" >/dev/null
mkdir -p "$app/Contents/Resources/Licenses"
cp LICENSE Licenses/DynamicNotchKit.txt "$app/Contents/Resources/Licenses/"

if [[ "${1:-}" == --universal ]]; then
    binaries=()
    helpers=()
    chrome_hosts=()
    for arch in "${architectures[@]}"; do
        swift build -c release --arch "$arch"
        bin_path=$(swift build -c release --arch "$arch" --show-bin-path)
        binaries+=("$bin_path/Turnbell")
        helpers+=("$bin_path/turnbell-hook")
        chrome_hosts+=("$bin_path/notch-chrome-host")
    done
    /usr/bin/lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/Notch"
    /usr/bin/lipo -create "${chrome_hosts[@]}" -output "$app/Contents/Helpers/notch-chrome-host"
    /usr/bin/lipo -create "${helpers[@]}" -output "$app/Contents/Helpers/turnbell-hook"
else
    swift build -c release
    bin_path=$(swift build -c release --show-bin-path)
    cp "$bin_path/Turnbell" "$app/Contents/MacOS/Notch"
    cp "$bin_path/turnbell-hook" "$bin_path/notch-chrome-host" "$app/Contents/Helpers/"
fi

swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" scripts/make-icon.swift "$app/Contents/Resources/Notch.icns"
/usr/bin/codesign --force --sign - --identifier com.g4nesh.Turnbell.youtube "$app/Contents/Helpers/notch-chrome-host"
/usr/bin/codesign --force --sign - --identifier com.g4nesh.Turnbell.hook "$app/Contents/Helpers/turnbell-hook"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict --deep "$app"

if ! /usr/bin/shlock -p "$$" -f "$publish_lock"; then
    echo "Another build is replacing $output. Retry when it finishes." >&2
    exit 1
fi
lock_held=true
if [[ -e "$output" || -L "$output" ]]; then
    if [[ -L "$output" || ! -f "$output/Contents/Info.plist" ]] ||
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$output/Contents/Info.plist")" != com.g4nesh.Turnbell ]]; then
        echo "A different item already exists at $output" >&2
        exit 1
    fi
    mv "$output" "$staging/previous.app"
fi
mv "$app" "$output"
echo "$output"
