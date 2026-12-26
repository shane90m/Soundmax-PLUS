#!/bin/bash
# Build only. No installation, running process or audio route changes.
set -euo pipefail
cd "$(dirname "$0")"
SDK=$(xcrun --sdk macosx --show-sdk-path)
ARCHS="arm64 x86_64"
APP="build/public/Sonoir.app"
FLAGS="-D PUBLIC_RELEASE"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BASE=$(dirname "$APP")
parts=()
for arch in $ARCHS; do
TARGET="$arch-apple-macos13.0"
parts+=("$BASE/program-$arch")
xcrun clang -std=gnu11 -Wall -Werror -O3 -target "$TARGET" -isysroot "$SDK" -c Sonoir/Audio/Render.c -o "$BASE/Render-$arch.o"
xcrun swiftc $FLAGS -module-cache-path build/cache -O -parse-as-library -sdk "$SDK" -target "$TARGET" -import-objc-header Sonoir/Audio/Render.h \
  Sonoir/Audio/AudioEngine.swift Sonoir/Audio/Headroom.swift Sonoir/Audio/MixPlan.swift Sonoir/Audio/NativeCapture.swift Sonoir/Audio/Recording.swift Sonoir/Audio/SpectrumAnalyzer.swift Sonoir/ContentView.swift Sonoir/Genre/AdaptiveEQ.swift Sonoir/Genre/Discogs.swift Sonoir/Genre/GenreCurves.swift Sonoir/Genre/GenreRouter.swift Sonoir/Genre/GenreViews.swift Sonoir/Genre/LocalPlayback.swift Sonoir/Genre/MusicTrack.swift Sonoir/Genre/SpotifyClient.swift Sonoir/Genre/TrackMemory.swift Sonoir/Models/AudioDeviceManager.swift Sonoir/Models/AutoEQManager.swift Sonoir/Models/DeviceProfile.swift Sonoir/Models/EQModel.swift Sonoir/Models/EQPreset.swift Sonoir/Models/LaunchAtLogin.swift Sonoir/Models/VolumeKeys.swift Sonoir/PanelPlacement.swift Sonoir/Preferences.swift Sonoir/SonoirApp.swift Sonoir/Views/ArtworkLoader.swift Sonoir/Views/AutoEQView.swift Sonoir/Views/EQPlotView.swift Sonoir/Views/FlowSupport.swift Sonoir/Views/NowPlayingView.swift "$BASE/Render-$arch.o" -o "$BASE/program-$arch"
done
xcrun lipo -create "${parts[@]}" -output "$APP/Contents/MacOS/Sonoir"
sed -e 's/$(DEVELOPMENT_LANGUAGE)/en/' -e 's/$(EXECUTABLE_NAME)/Sonoir/' \
    -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/com.yourname.SoundMax/' -e 's/$(PRODUCT_NAME)/Sonoir/' \
    Sonoir/Info.plist > "$APP/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string uk.soundmax.SoundMaxBeta "$APP/Contents/Info.plist"
    plutil -replace CFBundleName -string "Sonoir Beta" "$APP/Contents/Info.plist"
xcrun swift -module-cache-path build/cache scripts/pack-icon.swift "$APP/Contents/Resources/Sonoir.icns"
IDENTITY="${SOUNDMAX_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/{n++; hash=$2} END {if(n==1) print hash}' || true)"
fi
if [[ -n "$IDENTITY" && "$IDENTITY" != "-" ]]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" --entitlements Sonoir/Sonoir.entitlements "$APP"
else
    echo "Local test only (ad hoc signature)"
    codesign --force --sign - --entitlements Sonoir/Sonoir.entitlements "$APP"
fi
codesign --verify --strict --verbose "$APP"
echo "Built $PWD/$APP. Quit any other Sonoir or SoundMax before opening."
