#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
[[ -x artifacts/拾光恢復.app/Contents/MacOS/RecoveryWorker ]] || ./build.sh
/usr/bin/clang -O2 -Wall -Wextra -c Sources/DiskAccessTransport.c -o build/DiskAccessTransport.o
disk_access=(-import-objc-header Sources/DiskAccessTransport.h Sources/DiskAccess.swift build/DiskAccessTransport.o)
candidate_sources=(Sources/Core.swift Sources/RecoveryCatalog.swift Sources/AsyncWorkLimiter.swift
    Sources/TransportPreview.swift Sources/VideoDecoder.swift Sources/CandidatePreview.swift)
model_sources=("${candidate_sources[@]}" Sources/Comparison.swift Sources/PhotoDecoder.swift
    Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/ResultsProjection.swift
    Sources/Localization.swift Sources/DiskMonitor.swift Sources/RecoveryWorkspace.swift Sources/AppModel.swift)
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Tests/CoreChecks.swift -o build/CoreChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library "${disk_access[@]}" "${model_sources[@]}" Tests/InterfaceChecks.swift -o build/InterfaceChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library "${disk_access[@]}" "${model_sources[@]}" Tests/LiveDriveChecks.swift -o build/LiveDriveChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/Comparison.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Tests/PhotoCatalogChecks.swift -o build/PhotoCatalogChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/AsyncWorkLimiter.swift Sources/TransportPreview.swift Sources/VideoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/MediaDetails.swift Sources/MediaTransfer.swift Tests/MediaChecks.swift -o build/MediaChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library "${disk_access[@]}" "${model_sources[@]}" Tests/ResultsPerformanceChecks.swift -o build/ResultsPerformanceChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/AsyncWorkLimiter.swift Tests/SchedulingChecks.swift -o build/SchedulingChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Tests/VideoCatalogChecks.swift -o build/VideoCatalogChecks
cp artifacts/拾光恢復.app/Contents/MacOS/ExtentMap build/ExtentMap
build/CoreChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/RecoveryCatalog.swift Tests/CatalogJournalChecks.swift -o build/CatalogJournalChecks
build/CatalogJournalChecks
build/InterfaceChecks Localizations/messages.json --demo
build/LiveDriveChecks
build/ResultsPerformanceChecks --demo
build/SchedulingChecks
/usr/bin/python3 Tests/make_fat12_fixture.py Assets/Opening build/disk-access-fixture.img
/usr/bin/swiftc -O -swift-version 5 -parse-as-library "${disk_access[@]}" Sources/Core.swift Tests/DiskAccessChecks.swift -o build/DiskAccessChecks
build/DiskAccessChecks artifacts/拾光恢復.app/Contents/Resources Assets/Opening build/disk-access-fixture.img
/usr/bin/python3 Tests/comparison_checks.py
/usr/bin/python3 Tests/embedded_checks.py
build/PhotoCatalogChecks
/usr/bin/swift Tests/MakeFixtures.swift build/fixtures
/usr/bin/swiftc -O -swift-version 5 -parse-as-library "${disk_access[@]}" "${candidate_sources[@]}" Tests/CandidatePreviewChecks.swift -o build/CandidatePreviewChecks
build/CandidatePreviewChecks build/fixtures
/usr/bin/python3 Tests/catalog_checks.py
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/AsyncWorkLimiter.swift Sources/TransportPreview.swift Sources/VideoDecoder.swift Sources/LocalVision.swift Tests/VisionChecks.swift -o build/VisionChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/AsyncWorkLimiter.swift Sources/TransportPreview.swift Sources/VideoDecoder.swift Sources/LocalVision.swift Sources/Comparison.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/ResultsProjection.swift Sources/RecoveryCatalog.swift Sources/MediaLibrarySearch.swift Tests/MediaChatChecks.swift -o build/MediaChatChecks
build/MediaChatChecks
/usr/bin/python3 Tests/vision_checks.py
build/VideoCatalogChecks build/fixtures
build/MediaChecks build/fixtures
Tests/check_duplicates.sh
/usr/bin/python3 Tests/legacy_video_checks.py
/usr/bin/python3 Tests/integration.py
/usr/bin/codesign --verify --deep --strict artifacts/拾光恢復.app
