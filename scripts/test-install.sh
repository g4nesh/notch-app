#!/bin/bash
# Offline on macOS. Network, application launches and real install locations are isolated.
set -eu
set -o pipefail
test_script="$(cd "$(dirname "$0")" && pwd)/test-install.sh"
source "${test_script%/*}/install.sh"

if [[ "${1:-}" == --run ]]; then
    download() {
        case "$1" in
            "https://api.github.com/repos/$repo/releases/latest") /bin/cp "$test_dir/release.json" "$2" ;;
            "https://github.com/$repo/releases/download/$tag/$asset") /bin/cp "$test_dir/release.zip" "$2" ;;
            *) fail "Unexpected URL: $1" ;;
        esac
    }
    app_process() {
        if [[ -n "${foreign_instance:-}" ]]; then fail "Another copy is running"; fi
        if [[ "$1" == stop ]]; then echo yes; fi
    }
    launch_app() {
        local installed
        installed=$(app_field "$1" CFBundleVersion)
        printf '%s\n' "$installed" >> "$test_dir/opened"
        if [[ "$installed" == "${interrupt_build:-}" ]]; then /bin/sh -c 'kill -TERM "$PPID"'; fi
        [[ "$installed" != "${fail_open_build:-}" ]]
    }
    install_release "$test_dir/System Apps" "$test_dir/User Apps" "${test_os:-13.6}" "$(/usr/bin/uname -m)"
    exit
fi

test_dir=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/notch install.XXXXXXXX")
export test_dir
trap '/bin/rm -rf "$test_dir"' EXIT
repo_zip="$test_dir/release.zip"
fixture="$test_dir/build/Notch.app"
user_copy="$test_dir/User Apps/Notch.app"
system_copy="$test_dir/System Apps/Notch.app"

release_json() {
    local version="$1" sum
    sum=$(/usr/bin/shasum -a 256 "$repo_zip")
    printf '{"tag_name":"v%s","assets":[{"name":"other","digest":null},{"name":"%s","digest":"sha256:%s"}]}\n' \
        "$version" "$asset" "${sum%% *}" > "$test_dir/release.json"
}
pack() {
    /bin/rm -f "$repo_zip"
    /usr/bin/ditto -c -k --keepParent "$fixture" "$repo_zip"
    release_json "$1"
}
make_release() {
    local version="$1" number="$2" identifier="${3:-$bundle_id}"
    /bin/rm -rf "$fixture"
    /bin/mkdir -p "$fixture/Contents/MacOS" "$fixture/Contents/Resources"
    /bin/cp /usr/bin/true "$fixture/Contents/MacOS/Notch"
    cat > "$fixture/Contents/Info.plist" <<PLIST
<?xml version="1.0"?><plist version="1.0"><dict>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleExecutable</key><string>Notch</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$number</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
    echo "$version" > "$fixture/Contents/Resources/note"
    /usr/bin/codesign --force --sign - "$fixture" >/dev/null 2>&1
    pack "$version"
}
run() {
    /bin/bash "$test_script" --run > "$test_dir/log" 2>&1 || { /bin/cat "$test_dir/log"; return 1; }
}
reject() {
    if /bin/bash "$test_script" --run > "$test_dir/log" 2>&1; then fail "Expected failure: $1"; fi
    /usr/bin/grep -Fq "$1" "$test_dir/log" || { /bin/cat "$test_dir/log"; fail "Unexpected failure, expected: $1"; }
}
current() { [[ "$(app_field "$1" CFBundleVersion)" == "$2" ]]; }

make_release 0.9.3 14
run # New, user-local install; both directories contain spaces.
current "$user_copy" 14
first_inode=$(/usr/bin/stat -f %i "$user_copy")
/bin/mkdir -p "${system_copy%/*}"
run # Prefer the existing user copy even when /Applications is now writable.
[[ "$first_inode" == "$(/usr/bin/stat -f %i "$user_copy")" && ! -e "$system_copy" ]]
/usr/bin/grep -q 'already installed' "$test_dir/log"

make_release 0.10.0 15
/bin/mkdir -p "$test_dir/User Data"
echo keep > "$test_dir/User Data/history"
fail_open_build=15 reject 'Rolling back'
current "$user_copy" 14
[[ "$first_inode" == "$(/usr/bin/stat -f %i "$user_copy")" ]]
[[ "$(tail -n 1 "$test_dir/opened")" == 14 ]]
if interrupt_build=15 /bin/bash "$test_script" --run > "$test_dir/log" 2>&1; then fail 'Interrupted upgrade accepted'; fi
current "$user_copy" 14
[[ "$first_inode" == "$(/usr/bin/stat -f %i "$user_copy")" ]]
foreign_instance=yes reject 'Another copy is running'
current "$user_copy" 14
run
current "$user_copy" 15
[[ -f "$test_dir/User Data/history" ]]

# A valid download cannot overwrite a second installation or another app.
cp -R "$user_copy" "$system_copy"
reject 'Two copies exist'
/bin/rm -rf "$user_copy"
run
current "$system_copy" 15

make_release 0.9.3 14
reject 'newer'
make_release 0.10.1 16
printf x >> "$repo_zip"
reject 'checksum differs'
echo 'broken archive' > "$repo_zip"
release_json 0.10.1
if /bin/bash "$test_script" --run > "$test_dir/log" 2>&1; then fail 'Invalid ZIP accepted'; fi
make_release 0.10.1 16 com.example.other
reject 'Unexpected application bundle'
make_release 0.10.1 16
release_json 0.10.2
reject 'version differs'
release_json 0.10.1
test_os=12.6 reject 'requires macOS'
echo tampered >> "$fixture/Contents/Resources/note"
pack 0.10.1
reject 'signature is invalid'
current "$system_copy" 15

/bin/rm -rf "$system_copy"
make_release 0.10.1 16
fail_open_build=16 reject 'Rolling back'
[[ ! -e "$system_copy" ]]
/bin/mkdir -p "$system_copy"
reject 'Another item'
[[ -d "$system_copy" && ! -e "$system_copy/Contents" ]]
echo 'Installer checks passed.'
