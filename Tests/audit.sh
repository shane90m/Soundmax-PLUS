#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun clang -O2 -Wall -Werror Tests/Audit.c -framework AudioToolbox -o build/audit
xcrun swiftc -O -module-cache-path build/cache Tests/MixTests.swift Sonoir/Audio/{MixPlan,Headroom}.swift -o build/mix-tests
build/mix-tests >build/scenarios
build/audit
while read -r name bands; do build/audit "$name" $bands; done <build/scenarios
if [[ "${1:-}" == "--library" ]]; then
  xcrun swiftc -module-cache-path build/cache Tests/ReferenceAudit.swift Sonoir/Genre/{AdaptiveEQ,TrackMemory}.swift -o build/refaudit
  build/refaudit
fi
