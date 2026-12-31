#!/usr/bin/env bash
# Run on a disposable hosted Ubuntu runner inside xvfb-run and dbus-run-session.
set -euo pipefail
if [[ ${GITHUB_ACTIONS:-} != true || ${RUNNER_ENVIRONMENT:-} != github-hosted ]]; then
    echo 'Run the installer and clipboard checks only on a disposable hosted runner.' >&2
    exit 1
fi
cd "$(dirname "$0")/.."
package="$PWD/dist/Now-Playing-Linux-amd64.deb"
version=$(dpkg-deb -f "$package" Version)
if [[ -e /usr/bin/now-playing ]] || dpkg-query -W now-playing >/dev/null 2>&1; then
    echo 'Use a clean runner without a previous installation.' >&2
    exit 1
fi
stage=$(mktemp -d)
export XDG_DATA_HOME="$stage/data" LIBGL_ALWAYS_SOFTWARE=1
state="$XDG_DATA_HOME/io.github.dp3000.nowplaying"
mkdir -p "$state"
pid=
cleanup() {
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi
    if dpkg-query -W now-playing >/dev/null 2>&1; then sudo dpkg --purge now-playing; fi
}
trap cleanup EXIT

launch() {
    # Rendering runs app logic. Confirm that it prunes only the expired synthetic play.
    printf '{"plays":[{"track":{"player":"spotify","artist":"Demo","title":"expired"},"qualified_at":1,"seconds":40},{"track":{"player":"spotify","artist":"Demo","title":"recent"},"qualified_at":%s,"seconds":40}],"shared_through":0}' "$(date +%s)" > "$state/history.json"
    /usr/bin/now-playing &
    pid=$!
    local window=""
    for i in {1..100}; do
        kill -0 "$pid"
        window=$(xdotool search --onlyvisible --name 'Now Playing' 2>/dev/null | head -1 || true)
        if [[ -n "$window" ]] && ! grep -q expired "$state/history.json"; then break; fi
        sleep 0.25
    done
    [[ -n "$window" && -f "$state/monitor.lock" ]]
    grep -q recent "$state/history.json"
    if grep -q expired "$state/history.json"; then exit 1; fi
    # Xvfb has no window manager. Exercise the app's own keyboard handler.
    xdotool windowfocus --sync "$window"
    xdotool key --clearmodifiers ctrl+q
    for i in {1..50}; do
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 0.2
    done
    if kill -0 "$pid" 2>/dev/null; then echo 'No response to Ctrl+Q.' >&2; exit 1; fi
    wait "$pid"
    pid=
    echo "Now Playing $version rendered, pruned history and closed on Ctrl+Q."
}

check_release() {
    [[ "$(dpkg-query -W -f='${Version}' now-playing)" == "$version" ]]
    test -x /usr/bin/now-playing
    test -s /usr/share/applications/now-playing.desktop
    test -s /usr/share/doc/now-playing/third-party.txt
    launch
    sudo dpkg --purge now-playing
    [[ ! -e /usr/bin/now-playing && ! -e /usr/share/applications/now-playing.desktop ]]
    grep -q recent "$state/history.json"
}

sudo apt-get install -y "$package"
check_release
# There is no previous Linux release. Repackage this binary with an earlier version.
dpkg-deb -R "$package" "$stage/prior"
sed -i "s/^Version:.*/Version: $version~smoke1/" "$stage/prior/DEBIAN/control"
dpkg-deb --root-owner-group --build "$stage/prior" "$stage/prior.deb"
sudo dpkg -i "$stage/prior.deb"
[[ "$(dpkg-query -W -f='${Version}' now-playing)" == "$version~smoke1" ]]
sudo dpkg -i "$package"
grep -q recent "$state/history.json"
check_release
cargo +stable test --locked clipboard_fixture -- --ignored --nocapture
