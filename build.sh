#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
mkdir -p build artifacts
if [[ ! -d vendor/testdisk-7.2 ]]; then
  /usr/bin/shasum -a 256 -c vendor/SHA256SUMS
  tar -xjf vendor/testdisk-7.2.tar.bz2 -C vendor
fi
/usr/bin/python3 patch_engine.py
if [[ ! -f vendor/testdisk-7.2/Makefile ]]; then
  (cd vendor/testdisk-7.2 && ./configure --quiet --without-ncurses --disable-qt --without-ext2fs --without-ntfs --without-ntfs3g --without-ewf --without-reiserfs --without-jpeg --disable-dependency-tracking > ../../build/configure.log 2>&1)
fi
make -C vendor/testdisk-7.2/src -j 4 photorec > build/engine-build.log 2>&1
app="$PWD/artifacts/拾光恢復.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/engine" "$app/Contents/Resources/Licenses"
cp vendor/testdisk-7.2/src/photorec "$app/Contents/Resources/engine/photorec"
cp vendor/testdisk-7.2/COPYING "$app/Contents/Resources/Licenses/PhotoRec-GPL.txt"
cp vendor/testdisk-7.2.tar.bz2 "$app/Contents/Resources/Licenses/"
cp patch_engine.py "$app/Contents/Resources/Licenses/"
cp THIRD_PARTY.md "$app/Contents/Resources/Licenses/"
cp 使用說明.txt "$app/Contents/Resources/使用說明.txt"
cp Scripts/compare_existing.py "$app/Contents/Resources/"
cp Scripts/compare_embedded.py "$app/Contents/Resources/"
cp Assets/guangdong-home-2000.png "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/Opening"
cp Assets/Opening/{entrance,room,wallpaper,soda,lane}.jpg "$app/Contents/Resources/Opening/"
/usr/bin/python3 Scripts/make_opening_disk.py Assets/Opening "$app/Contents/Resources/Opening/summer.img"
mkdir -p "$app/Contents/Resources/Localizations"
cp Localizations/{messages,manual}.json "$app/Contents/Resources/Localizations/"
/usr/bin/clang -O2 -Wall -Wextra -target arm64-apple-macosx14.0 -c Sources/DiskAccessTransport.c -o build/DiskAccessTransport.o
disk_access=(-import-objc-header Sources/DiskAccessTransport.h Sources/DiskAccess.swift build/DiskAccessTransport.o)
/usr/bin/swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 "${disk_access[@]}" Sources/Core.swift Sources/Worker.swift -o "$app/Contents/MacOS/RecoveryWorker"
/usr/bin/clang -O2 -Wall -Wextra -target arm64-apple-macosx14.0 Sources/ExtentMap.c -o "$app/Contents/MacOS/ExtentMap"
/usr/bin/swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library "${disk_access[@]}" Sources/Core.swift Sources/Comparison.swift Sources/PhotoDecoder.swift Sources/TransportPreview.swift Sources/VideoDecoder.swift Sources/MediaDetails.swift Sources/MediaTransfer.swift Sources/PhotoCatalog.swift Sources/VideoCatalog.swift Sources/ResultsProjection.swift Sources/AsyncWorkLimiter.swift Sources/Localization.swift Sources/RecoveryWorkspace.swift Sources/AppModel.swift Sources/OpeningStory.swift Sources/OpeningView.swift Sources/VideoPlayback.swift Sources/PreviewWindow.swift Sources/LocalVision.swift Sources/VisionPanel.swift Sources/ClassicAppearance.swift Sources/XPWindow.swift Sources/XPFilePicker.swift Sources/FeatureManual.swift Sources/App.swift -o "$app/Contents/MacOS/ShiguangRecovery"
/usr/bin/swift Scripts/MakeIcon.swift "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/Info.plist"
signing_identity="${SHIGUANG_SIGNING_IDENTITY:--}"
/usr/bin/codesign --force --sign "$signing_identity" "$app/Contents/Resources/engine/photorec"
/usr/bin/codesign --force --sign "$signing_identity" "$app/Contents/MacOS/RecoveryWorker"
/usr/bin/codesign --force --sign "$signing_identity" "$app/Contents/MacOS/ExtentMap"
/usr/bin/codesign --force --sign "$signing_identity" "$app"
print "Built: $app"
