#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml)
binary=${1:-target/release/now-playing}
root=$(mktemp -d target/deb.XXXXXX)
mkdir -p "$root/DEBIAN" dist
install -Dm755 "$binary" "$root/usr/bin/now-playing"
install -Dm644 ../assets/Sorbet.png "$root/usr/share/pixmaps/now-playing.png"
install -Dm644 packaging/now-playing.desktop "$root/usr/share/applications/now-playing.desktop"
install -Dm644 ../LICENSE "$root/usr/share/doc/now-playing/copyright"
install -Dm644 README.md "$root/usr/share/doc/now-playing/README.md"
python3 packaging/notices.py x86_64-unknown-linux-gnu "$root/usr/share/doc/now-playing/third-party.txt"
cat > "$root/DEBIAN/control" <<CONTROL
Package: now-playing
Version: $version
Section: sound
Priority: optional
Architecture: amd64
Maintainer: Now Playing contributors <dp3000@users.noreply.github.com>
Homepage: https://github.com/dp3000/now-playing
Depends: libc6 (>= 2.35), libgcc-s1, libgl1, libegl1, libxkbcommon0, libxkbcommon-x11-0, libx11-6, libxi6, libxcursor1, libxrandr2, libwayland-client0, xdg-utils
Description: Local listening recaps for MPRIS players
 Track plays while the window is open and create shareable captions and images.
CONTROL
chmod 755 "$root"
dpkg-deb --root-owner-group --build "$root" dist/Now-Playing-Linux-amd64.deb
dpkg-deb --info dist/Now-Playing-Linux-amd64.deb
