set -eu
swiftc -O -module-cache-path build/cache Tests/Migration.swift Sonoir/Audio/Recording.swift -o build/migration
build/migration
