#!/bin/zsh
# Exercise Sparkle in an empty account, without touching a maintainer's running app.
set -euo pipefail
cd "${0:A:h:h}"
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
sdk=$(./build-tools/sparkle.sh)
work=$(mktemp -d "$RUNNER_TEMP/update.XXXXXXXX")
version=$(plutil -extract CFBundleShortVersionString raw build-tools/Info.plist)
build=$(plutil -extract CFBundleVersion raw build-tools/Info.plist)
cd "$work"
mkdir -p cli.app/Contents/{MacOS,Frameworks} Applications
# Compile the matching upstream CLI against the same checksum-verified framework.
base=https://raw.githubusercontent.com/sparkle-project/Sparkle/436ee087635f9632a2337e3f8ad0d91a6daeff65/sparkle-cli
for source in {SPUCommandLineDriver,SPUCommandLineUserDriver}.{h,m} main.m Info.plist; do
  curl -fsSL --proto '=https' --retry 3 "$base/$source" -o "$source"
done
shasum -a 256 --check <<'SUMS'
3f7d8efdd5b1be0e150ecb75795e70b0cd4fadbd1b18818b2dcf7c26f0dd6171  SPUCommandLineDriver.h
525cc91b76b7c88d3f0bc476cfdf0df72c50739c31d3ff71e9da9a6bb4773c42  SPUCommandLineUserDriver.h
0924b26df77f726afafed2bb149998c4c27813574c0a9e67ddf69cc0419490b1  SPUCommandLineDriver.m
7e23c34763c74afbdbb7095cdd02d23343e9d0836e358e9da1099ff198e51600  SPUCommandLineUserDriver.m
6df90a46bc481a76261f1b5c1a3123572f316fa3dc4463ab4269e2f5ecd0051e  main.m
0d04f5392050cf6ecd2f50ea7c06799f77878328ca3838fc707a4439cb17b852  Info.plist
SUMS
plist=cli.app/Contents/Info.plist
cp Info.plist "$plist"
plutil -replace CFBundleIdentifier -string org.example.NowPlayingUpdateTest "$plist"
plutil -replace CFBundleName -string sparkle "$plist"
plutil -replace CFBundleExecutable -string sparkle "$plist"
plutil -replace CFBundleShortVersionString -string 2.11.2 "$plist"
plutil -replace CFBundleVersion -string 1 "$plist"
plutil -replace LSMinimumSystemVersion -string 13.0 "$plist"
ditto "$sdk/Sparkle.framework" cli.app/Contents/Frameworks/Sparkle.framework
clang -fobjc-arc -DSPU_OBJC_DIRECT_MEMBERS= -DSPU_OBJC_DIRECT= -F "$sdk" \
  -framework Sparkle -framework Cocoa -Wl,-rpath,@executable_path/../Frameworks \
  ./*.m -o cli.app/Contents/MacOS/sparkle
codesign -s - cli.app
releases=https://github.com/dp3000/now-playing/releases/download
curl -fsSL --retry 3 "$releases/v2.4/Now-Playing.zip" -o previous.zip
echo 'b83ff1a0c2167f944d62b21aef596654131a11473a4171a10893b08eba3996a0  previous.zip' | shasum -a 256 --check
ditto -xk previous.zip Applications
app="$work/Applications/Now Playing.app"
team() { codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
previous=$(team)
[[ -n "$previous" && "$previous" != "not set" ]]
# Leave the original signed feed URL and validation policy intact.
cli.app/Contents/MacOS/sparkle "$app" --check-immediately --verbose
[[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$version" ]]
[[ "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" == "$build" ]]
[[ "$(team)" == "$previous" ]]
codesign --verify --deep --strict --all-architectures "$app"
xcrun stapler validate "$app"
spctl -a -vv -t exec "$app"
echo "Sparkle installed $version ($build) over 2.4 from the public feed."
