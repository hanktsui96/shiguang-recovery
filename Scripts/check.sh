#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
[[ -x artifacts/拾光恢復.app/Contents/MacOS/RecoveryWorker ]] || ./build.sh
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Tests/CoreChecks.swift -o build/CoreChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/Comparison.swift Sources/PhotoCatalog.swift Sources/Localization.swift Sources/AppModel.swift Tests/InterfaceChecks.swift -o build/InterfaceChecks
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/Comparison.swift Sources/PhotoCatalog.swift Tests/PhotoCatalogChecks.swift -o build/PhotoCatalogChecks
cp artifacts/拾光恢復.app/Contents/MacOS/ExtentMap build/ExtentMap
build/CoreChecks
build/InterfaceChecks Localizations/messages.json --demo
/usr/bin/python3 Tests/comparison_checks.py
/usr/bin/python3 Tests/embedded_checks.py
build/PhotoCatalogChecks
/usr/bin/swift Tests/MakeFixtures.swift build/fixtures
/usr/bin/python3 Tests/integration.py
/usr/bin/codesign --verify --deep --strict artifacts/拾光恢復.app
