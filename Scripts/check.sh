#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
[[ -x artifacts/拾光恢復.app/Contents/MacOS/RecoveryWorker ]] || ./build.sh
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Tests/CoreChecks.swift -o build/CoreChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/Comparison.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/ResultsProjection.swift Sources/Localization.swift Sources/RecoveryWorkspace.swift Sources/AppModel.swift Tests/InterfaceChecks.swift -o build/InterfaceChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/Comparison.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Tests/PhotoCatalogChecks.swift -o build/PhotoCatalogChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/VideoDecoder.swift Tests/MediaChecks.swift -o build/MediaChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/Comparison.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/ResultsProjection.swift Sources/Localization.swift Sources/RecoveryWorkspace.swift Sources/AppModel.swift Tests/ResultsPerformanceChecks.swift -o build/ResultsPerformanceChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/AsyncWorkLimiter.swift Tests/SchedulingChecks.swift -o build/SchedulingChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Tests/VideoCatalogChecks.swift -o build/VideoCatalogChecks
cp artifacts/拾光恢復.app/Contents/MacOS/ExtentMap build/ExtentMap
build/CoreChecks
build/InterfaceChecks Localizations/messages.json --demo
build/ResultsPerformanceChecks --demo
build/SchedulingChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/OpeningStory.swift Tests/OpeningChecks.swift -o build/OpeningChecks
build/OpeningChecks artifacts/拾光恢復.app/Contents/Resources Assets/Opening/height.jpg
/usr/bin/python3 Tests/comparison_checks.py
/usr/bin/python3 Tests/embedded_checks.py
build/PhotoCatalogChecks
/usr/bin/swift Tests/MakeFixtures.swift build/fixtures
build/VideoCatalogChecks build/fixtures
build/MediaChecks build/fixtures
/usr/bin/python3 Tests/integration.py
/usr/bin/codesign --verify --deep --strict artifacts/拾光恢復.app
