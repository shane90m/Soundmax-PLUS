#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "$PWD/build/pack.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/stage"
app="$tmp/stage/Sonoir Beta.app"
ditto build/public/Sonoir.app "$app"
bin="$app/Contents/MacOS/Sonoir"
codesign --verify --strict --deep "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = uk.soundmax.SoundMaxBeta
archs=$(xcrun lipo -archs "$bin")
[[ "$archs" == *arm64* && "$archs" == *x86_64* ]]
ln -s /Applications "$tmp/stage/Applications"
cp scripts/BetaGuide.txt "$tmp/stage/READ ME FIRST.txt"
cp LICENSE "$tmp/stage/LICENSE.txt"
find "$tmp/stage" -type f
hdiutil makehybrid -hfs -hfs-volume-name 'Sonoir Beta' -o "$tmp/raw" "$tmp/stage"
raw=$(find "$tmp" -maxdepth 1 -name 'raw*' -type f | head -1)
python3 - "$raw" "$bin" <<'PY'
import sys,pathlib
image,binary=[pathlib.Path(p).read_bytes() for p in sys.argv[1:]]
assert binary in image
for value in ['/Users/','com.yourname.SoundMax','SoundMax/recordings-v16']:
    assert value.encode() not in image, value
assert b'SoundMax Beta/recordings-v16' in binary
PY
hdiutil convert "$raw" -format UDZO -o "$tmp/Beta.dmg"
hdiutil verify "$tmp/Beta.dmg"
mv "$tmp/Beta.dmg" Sonoir-16.4.1-Beta.dmg
shasum -a 256 Sonoir-16.4.1-Beta.dmg
