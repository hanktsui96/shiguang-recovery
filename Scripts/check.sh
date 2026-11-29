#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
[[ -x artifacts/拾光恢復.app/Contents/MacOS/RecoveryWorker ]] || ./build.sh
/usr/bin/clang -O2 -Wall -Wextra -c Sources/DiskAccessTransport.c -o build/DiskAccessTransport.o
disk_access=(-import-objc-header Sources/DiskAccessTransport.h Sources/DiskAccess.swift build/DiskAccessTransport.o)
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Tests/CoreChecks.swift -o build/CoreChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library "${disk_access[@]}" Sources/Core.swift Sources/Comparison.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/ResultsProjection.swift Sources/Localization.swift Sources/RecoveryWorkspace.swift Sources/AppModel.swift Tests/InterfaceChecks.swift -o build/InterfaceChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/Comparison.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Tests/PhotoCatalogChecks.swift -o build/PhotoCatalogChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/AsyncWorkLimiter.swift Sources/TransportPreview.swift Sources/VideoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/MediaDetails.swift Sources/MediaTransfer.swift Tests/MediaChecks.swift -o build/MediaChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library "${disk_access[@]}" Sources/Core.swift Sources/Comparison.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/ResultsProjection.swift Sources/Localization.swift Sources/RecoveryWorkspace.swift Sources/AppModel.swift Tests/ResultsPerformanceChecks.swift -o build/ResultsPerformanceChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/AsyncWorkLimiter.swift Tests/SchedulingChecks.swift -o build/SchedulingChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Tests/VideoCatalogChecks.swift -o build/VideoCatalogChecks
cp artifacts/拾光恢復.app/Contents/MacOS/ExtentMap build/ExtentMap
build/CoreChecks
build/InterfaceChecks Localizations/messages.json --demo
build/ResultsPerformanceChecks --demo
build/SchedulingChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/OpeningStory.swift Tests/OpeningChecks.swift -o build/OpeningChecks
build/OpeningChecks artifacts/拾光恢復.app/Contents/Resources Assets/Opening/height.jpg
/usr/bin/swiftc -O -swift-version 5 -parse-as-library "${disk_access[@]}" Sources/Core.swift Tests/DiskAccessChecks.swift -o build/DiskAccessChecks
build/DiskAccessChecks artifacts/拾光恢復.app/Contents/Resources Assets/Opening/height.jpg
/usr/bin/python3 Tests/comparison_checks.py
/usr/bin/python3 Tests/embedded_checks.py
build/PhotoCatalogChecks
/usr/bin/swift Tests/MakeFixtures.swift build/fixtures
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/AsyncWorkLimiter.swift Sources/TransportPreview.swift Sources/VideoDecoder.swift Sources/LocalVision.swift Tests/VisionChecks.swift -o build/VisionChecks
/usr/bin/python3 Tests/vision_checks.py
build/VideoCatalogChecks build/fixtures
build/MediaChecks build/fixtures
/usr/bin/python3 Tests/legacy_video_checks.py
/usr/bin/python3 Tests/integration.py
/usr/bin/codesign --verify --deep --strict artifacts/拾光恢復.app
