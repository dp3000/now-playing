#!/bin/zsh
# Launch only on a hosted runner with an empty account. Never touch a developer's profile.
set -euo pipefail
cd "${0:A:h:h}"
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
[[ ! -e "$HOME/Library/Application Support/io.github.dp3000.nowplaying" ]]
testdir=$(mktemp -d "$RUNNER_TEMP/Install.XXXXXXXX")
mountpoint="$testdir/volume"
mkdir "$mountpoint" "$testdir/Applications"
installed="$testdir/Applications/Now Playing.app"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mountpoint" dist/Now-Playing.dmg
trap 'hdiutil detach "$mountpoint"' EXIT
[[ $(readlink "$mountpoint/Applications") == /Applications ]]
test -s "$mountpoint/.DS_Store"
test -s "$mountpoint/.background.tiff"
ditto "$mountpoint/Now Playing.app" "$installed"
check_launch() {
    local app="$1"
    codesign --verify --deep --strict --all-architectures "$app"
    [[ ! -e "$app/Contents/Resources/Captions" ]]
    for cpu in arm64 x86_64; do lipo "$app/Contents/MacOS/NowPlaying" -verify_arch "$cpu"; done
    "$app/Contents/MacOS/NowPlaying" -SUEnableAutomaticChecks NO -SUAutomaticallyUpdate NO &
    local pid=$!
    sleep 6
    kill -0 "$pid"
    kill -TERM "$pid"
    wait "$pid" || [[ $? == 143 ]]
    echo "Launched $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") on $(uname -m)"
}
check_launch "$installed"
mv "$installed" "$testdir/clean.app"
curl -fsSL --retry 3 https://github.com/dp3000/now-playing/releases/download/v2.4/Now-Playing.zip -o "$testdir/previous.zip"
echo "b83ff1a0c2167f944d62b21aef596654131a11473a4171a10893b08eba3996a0  $testdir/previous.zip" | shasum -a 256 --check
ditto -xk "$testdir/previous.zip" "$testdir/Applications"
check_launch "$installed"
mv "$installed" "$testdir/previous.app"
ditto -xk dist/Now-Playing.zip "$testdir/Applications"
cmp "$installed/Contents/MacOS/NowPlaying" "$testdir/clean.app/Contents/MacOS/NowPlaying"
check_launch "$installed"
