#!/bin/bash
# Install the latest public macOS release. Runs with the Bash shipped by macOS.
set -eu
set -o pipefail

repo=g4nesh/notch-app
asset=Notch-macOS.zip
bundle_id=com.g4nesh.Turnbell

fail() { printf 'Notch: %s\n' "$*" >&2; exit 1; }
download() {
    /usr/bin/curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 180 --retry 2 --output "$2" "$1"
}
field() { /usr/bin/plutil -extract "$2" raw -o - "$1"; }
app_field() { field "$1/Contents/Info.plist" "$2"; }
exists() { [[ -e "$1" || -L "$1" ]]; }

# All supported targets use numeric, dot-separated macOS versions.
at_least() {
    /usr/bin/awk -v actual="$1" -v required="$2" 'BEGIN {
        split(actual,a,"."); split(required,b,".")
        for (i=1;i<=3;i++) {
            if (a[i]+0>b[i]+0) exit 0
            if (a[i]+0<b[i]+0) exit 1
        }
    }'
}

choose_destination() {
    local system="$1/Notch.app" user="$2/Notch.app"
    if exists "$system"; then
        if exists "$user" && ! [[ "$system" -ef "$user" ]]; then
            fail "Two copies exist at $system and $user. Keep the copy you use, then run the installer again."
        fi
        printf '%s\n' "$system"
    elif exists "$user"; then
        printf '%s\n' "$user"
    elif [[ -d "$1" && -w "$1" ]]; then
        printf '%s\n' "$system"
    else
        printf '%s\n' "$user"
    fi
}

fetch_release() {
    local json="$1/release.json" archive="$1/$asset" i=0 name digest actual
    download "https://api.github.com/repos/$repo/releases/latest" "$json"
    tag=$(field "$json" tag_name) || fail "GitHub did not return a release tag."
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Unexpected release tag: $tag"
    while name=$(field "$json" "assets.$i.name" 2>/dev/null); do
        [[ "$name" != "$asset" ]] || break
        i=$((i+1))
    done
    [[ "$name" == "$asset" ]] || fail "Release $tag has no $asset."
    digest=$(field "$json" "assets.$i.digest") || fail "The release has no published SHA-256 digest."
    [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || fail "The release has no valid SHA-256 digest."
    printf 'Downloading Notch %s…\n' "${tag#v}"
    download "https://github.com/$repo/releases/download/$tag/$asset" "$archive"
    actual=$(/usr/bin/shasum -a 256 "$archive")
    [[ "${actual%% *}" == "${digest#sha256:}" ]] || fail "Download checksum differs from GitHub. The existing app is untouched."
    /usr/bin/unzip -tqq "$archive" || fail "The release ZIP is damaged."
    # bsdtar's default extraction checks reject absolute paths, '..' and writes through symlinks.
    /usr/bin/tar -xf "$archive" -C "$1" Notch.app || fail "Could not unpack Notch.app."
}

verify_app() {
    local app="$1" system_version="$2" architecture="$3" minimum
    [[ -d "$app" && ! -L "$app" && -x "$app/Contents/MacOS/Notch" ]] || fail "The release is missing the app executable."
    [[ "$(app_field "$app" CFBundleIdentifier)" == "$bundle_id" &&
       "$(app_field "$app" CFBundleExecutable)" == Notch &&
       "$(app_field "$app" CFBundlePackageType)" == APPL ]] || fail "Unexpected application bundle."
    [[ "$(app_field "$app" CFBundleShortVersionString)" == "${tag#v}" ]] || fail "The app version differs from the release tag."
    build=$(app_field "$app" CFBundleVersion)
    [[ "$build" =~ ^[1-9][0-9]{0,8}$ ]] || fail "Invalid application build number."
    minimum=$(app_field "$app" LSMinimumSystemVersion)
    [[ "$minimum" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] && at_least "$system_version" "$minimum" || fail "This release requires macOS $minimum or later."
    [[ "$(/usr/bin/file -b "$app/Contents/MacOS/Notch")" == *"$architecture"* ]] || fail "This release does not support $architecture."
    /usr/bin/codesign --verify --deep --strict --all-architectures "$app" || fail "The app signature is invalid."
}

app_process() {
    /usr/bin/osascript -l JavaScript - "$1" "$2" "$bundle_id" <<'JXA'
ObjC.import('AppKit');
function run(args) {
    const [action, path, identifier] = args;
    const target = $.NSURL.fileURLWithPath(path).URLByResolvingSymlinksInPath.path.js;
    function instances() {
        const matches = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(identifier);
        const apps = [];
        for (let i = 0; i < matches.count; i++) apps.push(matches.objectAtIndex(i));
        return apps;
    }
    function location(app) { return app.bundleURL.URLByResolvingSymlinksInPath.path.js; }
    function waitForChange() {
        // AppKit refreshes NSRunningApplication status on the main run loop.
        $.NSRunLoop.mainRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.1));
    }
    if (action === 'opened') {
        for (let i = 0; i < 80; i++) {
            if (instances().some(app => location(app) === target && app.finishedLaunching)) return;
            waitForChange();
        }
        throw Error('The installed copy did not finish launching.');
    }
    const running = instances();
    for (const app of running) {
        if (location(app) !== target) throw Error('Quit the copy running from ' + location(app) + ', then try again.');
    }
    if (action === 'check') return;
    for (const app of running) app.terminate;
    for (let i = 0; i < 80 && running.some(app => !app.terminated); i++) waitForChange();
    if (running.some(app => !app.terminated)) throw Error('Quit Notch from the menu bar, then run the installer again.');
    return running.length ? 'yes' : 'no';
}
JXA
}

rename_app() {
    # macOS rename flags: 2 exchanges two directories, 4 publishes only if the target is absent.
    /usr/bin/osascript -l JavaScript - "$1" "$2" "$3" <<'JXA'
ObjC.bindFunction('renamex_np', ['int', ['char *', 'char *', 'unsigned int']]);
function run(paths) {
    if ($.renamex_np(paths[0], paths[1], Number(paths[2])) !== 0) throw Error('Could not atomically move the app. Check the folder permissions.');
}
JXA
}

launch_app() { /usr/bin/open "$1" && app_process opened "$1"; }

install_release() (
    local destination parent lock stage='' incoming='' previous_inode='' new_inode='' changing=no was_running=no
    local tag build installed_build # tag and build are populated while verifying the download.
    destination=$(choose_destination "$1" "$2")
    parent=${destination%/*}
    /bin/mkdir -p "$parent"
    [[ -w "$parent" ]] || fail "Cannot update $destination. Move that copy to your Applications folder, then run the installer again."
    lock="$parent/.notch-install.lock"
    /usr/bin/shlock -p "$$" -f "$lock" || fail "Another installation is in progress, or the Applications folder is read-only."
    cleanup() {
        local result=$? preserve=no
        trap - EXIT
        trap '' HUP INT TERM
        set +e
        if [[ "$result" != 0 && "$changing" == yes ]]; then
            # Identify the old bundle by inode, including signals arriving immediately after an exchange.
            if [[ -n "$previous_inode" ]]; then
                if [[ "$(/usr/bin/stat -f %i "$incoming" 2>/dev/null)" == "$previous_inode" ]]; then
                    if ! app_process stop "$destination" >/dev/null || ! rename_app "$incoming" "$destination" 2; then
                        preserve=yes
                        printf 'Previous app retained at %s.\n' "$incoming" >&2
                    fi
                fi
                if [[ "$preserve" == no && "$was_running" == yes ]]; then launch_app "$destination"; fi
            elif [[ "$(/usr/bin/stat -f %i "$destination" 2>/dev/null)" == "$new_inode" ]]; then
                app_process stop "$destination" >/dev/null && rename_app "$destination" "$incoming" 4
            fi
        fi
        if [[ -n "$stage" && "$preserve" == no ]]; then /bin/rm -rf "$stage"; fi
        /bin/rm -f "$lock"
        exit "$result"
    }
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    stage=$(/usr/bin/mktemp -d "$parent/.notch-install.XXXXXXXX")
    incoming="$stage/Notch.app"
    fetch_release "$stage"
    verify_app "$incoming" "$3" "$4"
    app_process check "$destination"
    if exists "$destination"; then
        [[ ! -L "$destination" && "$(app_field "$destination" CFBundleIdentifier)" == "$bundle_id" ]] || fail "Another item already occupies $destination."
        installed_build=$(app_field "$destination" CFBundleVersion)
        if [[ "$installed_build" =~ ^[1-9][0-9]{0,8}$ ]] && (( installed_build > build )); then
            fail "The installed build ($installed_build) is newer than release $tag (build $build)."
        fi
        if [[ "$installed_build" == "$build" ]] && /usr/bin/diff -qr "$incoming" "$destination" >/dev/null &&
           /usr/bin/codesign --verify --deep --strict --all-architectures "$destination" 2>/dev/null; then
            launch_app "$destination"
            printf 'Notch %s is already installed at %s.\n' "${tag#v}" "$destination"
            exit 0
        fi
        previous_inode=$(/usr/bin/stat -f %i "$destination")
        was_running=$(app_process stop "$destination")
        changing=yes
        rename_app "$incoming" "$destination" 2
    else
        new_inode=$(/usr/bin/stat -f %i "$incoming")
        changing=yes
        rename_app "$incoming" "$destination" 4
    fi
    launch_app "$destination" || fail "macOS could not open the new app. Rolling back the installation."
    changing=no
    printf 'Opened Notch %s from %s. Look for the notch icon in your menu bar.\n' "${tag#v}" "$destination"
)

main() {
    [[ "$(/usr/bin/uname -s)" == Darwin ]] || fail "Notch runs on macOS."
    local version architecture
    version=$(/usr/bin/sw_vers -productVersion)
    architecture=$(/usr/bin/uname -m)
    at_least "$version" 13 || fail "Notch requires macOS 13 or later."
    [[ "$architecture" == arm64 || "$architecture" == x86_64 ]] || fail "Unsupported architecture: $architecture"
    install_release /Applications "$HOME/Applications" "$version" "$architecture"
}

# Execute only after the full installer has been read, including when piped to Bash.
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
