#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
suite_dir=$(mktemp -d /private/tmp/shiguang-duplicate-checks.XXXXXXXX)
trap 'rm -rf -- "$suite_dir"' EXIT
/usr/bin/python3 Tests/make_duplicate_fixtures.py "$suite_dir/job" > /dev/null
/usr/bin/swiftc -O -swift-version 5 -parse-as-library Sources/Core.swift Sources/PhotoDecoder.swift Sources/TransportPreview.swift Sources/DuplicateStore.swift Sources/DuplicateEvidence.swift Sources/DuplicateAnalysis.swift Tests/DuplicateChecks.swift -o build/DuplicateChecks
build/DuplicateChecks "$suite_dir/job"
