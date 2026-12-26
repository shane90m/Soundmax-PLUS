#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun clang -O2 -Wall -Werror -fsanitize=address,undefined Tests/RenderTests.c -framework AudioToolbox -o build/render-tests
build/render-tests
xcrun swiftc -module-cache-path build/cache -target "$(uname -m)-apple-macos13.0" -parse-as-library Tests/LogicTests.swift Sonoir/Audio/{MixPlan,Headroom}.swift Sonoir/Genre/{MusicTrack,LocalPlayback,TrackMemory,AdaptiveEQ}.swift Sonoir/Models/{DeviceProfile,EQModel,EQPreset,VolumeKeys}.swift -o build/logic-tests
build/logic-tests
xcrun clang -O2 -c Tests/AnalyzerFixture.c -o build/fixture.o
xcrun swiftc -module-cache-path build/cache -parse-as-library -import-objc-header Tests/AnalyzerFixture.h Tests/AnalyzerTests.swift Sonoir/Audio/Recording.swift Sonoir/Audio/{MixPlan,Headroom}.swift Sonoir/Audio/SpectrumAnalyzer.swift build/fixture.o -o build/analyzer-tests
build/analyzer-tests
xcrun swiftc -O -module-cache-path build/cache -parse-as-library -import-objc-header Tests/AnalyzerFixture.h Tests/RecordingTests.swift Sonoir/Audio/{MixPlan,Headroom,Recording,SpectrumAnalyzer}.swift build/fixture.o -o build/recording-tests
build/recording-tests
xcrun swiftc -module-cache-path build/cache Tests/PanelTests.swift Sonoir/PanelPlacement.swift -o build/panel-tests
build/panel-tests
