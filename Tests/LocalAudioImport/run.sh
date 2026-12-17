#!/bin/bash
set -euo pipefail
QA_DIR=$(mktemp -d "${RUNNER_TEMP:-/tmp}/local-audio-tests.XXXXXX")
# The macOS artwork tests exercise this C boundary only. The application's
# umbrella now also exports UIKit-only Pixie controls; those are covered by
# the simulator harness and cannot be imported into a macOS executable.
mkdir "$QA_DIR/module"
cp Sources/EeveeSpotifyC/include/LocalAudioNativeArtwork.h "$QA_DIR/module/"
cat > "$QA_DIR/module/module.modulemap" <<'EOF'
module EeveeSpotifyC {
    header "LocalAudioNativeArtwork.h"
    export *
}
EOF
xcrun swiftc -swift-version 5 -framework AVFoundation -framework ImageIO \
  Sources/EeveeSpotify/LocalFiles/LocalAudioImporter.swift \
  Sources/EeveeSpotify/LocalFiles/LocalAudioLibrary.swift \
  Sources/EeveeSpotify/LocalFiles/LocalAudioArtworkReader.swift \
  Sources/EeveeSpotify/LocalFiles/LocalAudioArtworkService.swift \
  Sources/EeveeSpotify/LocalFiles/LocalAudioArtworkDiagnostics.swift \
  Tests/LocalAudioImport/main.swift Tests/LocalAudioImport/LibraryChecks.swift \
  Tests/LocalAudioImport/RepairChecks.swift \
  Tests/LocalAudioImport/ArtworkChecks.swift Tests/LocalAudioImport/ArtworkServiceChecks.swift \
  Tests/LocalAudioImport/DiagnosticExportChecks.swift -o "$QA_DIR/local-audio-tests"
"$QA_DIR/local-audio-tests" 2>&1 | tee "${RUNNER_TEMP:-/tmp}/local-audio-result.txt"
xcrun clang -fobjc-arc -Werror=nullability-completeness -ISources/EeveeSpotifyC/include -c \
  Sources/EeveeSpotifyC/LocalAudioNativeArtwork.m -o "$QA_DIR/artwork-adapter.o"
xcrun clang -fobjc-arc -Werror=nullability-completeness -ISources/EeveeSpotifyC/include -c \
  Sources/EeveeSpotifyC/LocalAudioArtworkTrace.m -o "$QA_DIR/artwork-trace.o"
xcrun clang -fobjc-arc -Werror=nullability-completeness -ISources/EeveeSpotifyC/include -c \
  Sources/EeveeSpotifyC/LocalAudioArtworkViewTrace.m -o "$QA_DIR/artwork-view-trace.o"
xcrun clang -fobjc-arc -c Tests/LocalAudioNativeArtwork/Fixtures.m -o "$QA_DIR/artwork-fixtures.o"
xcrun clang -fobjc-arc -c Tests/LocalAudioNativeArtwork/DisplayFixtures.m -o "$QA_DIR/artwork-display-fixtures.o"
xcrun clang -fobjc-arc -c Tests/LocalAudioNativeArtwork/ViewFixtures.m -o "$QA_DIR/artwork-view-fixtures.o"
xcrun swiftc -swift-version 5 -framework AVFoundation -framework ImageIO \
  -I"$QA_DIR/module" -import-objc-header Tests/LocalAudioNativeArtwork/Fixtures.h \
  Sources/EeveeSpotify/LocalFiles/LocalAudioImporter.swift \
  Sources/EeveeSpotify/LocalFiles/LocalAudioLibrary.swift \
  Sources/EeveeSpotify/LocalFiles/LocalAudioArtworkReader.swift \
  Sources/EeveeSpotify/LocalFiles/LocalAudioArtworkService.swift \
  Sources/EeveeSpotify/LocalFiles/LocalAudioArtworkDiagnostics.swift \
  Tests/LocalAudioNativeArtwork/main.swift Tests/LocalAudioNativeArtwork/BoundaryChecks.swift \
  Tests/LocalAudioNativeArtwork/CoreBoundaryChecks.swift \
  Tests/LocalAudioNativeArtwork/DiagnosticChecks.swift \
  "$QA_DIR/artwork-adapter.o" "$QA_DIR/artwork-trace.o" "$QA_DIR/artwork-view-trace.o" "$QA_DIR/artwork-fixtures.o" \
  "$QA_DIR/artwork-display-fixtures.o" "$QA_DIR/artwork-view-fixtures.o" \
  -o "$QA_DIR/native-artwork-tests"
ARTWORK_DIAGNOSTIC_SAMPLE="${RUNNER_TEMP:-$QA_DIR}/local-audio-artwork-diagnostic.log" \
  "$QA_DIR/native-artwork-tests" 2>&1 | tee -a "${RUNNER_TEMP:-/tmp}/local-audio-result.txt"
xcrun clang -fobjc-arc -DEEVEE_ARTWORK_INVALID_LOAD -c Tests/LocalAudioNativeArtwork/Fixtures.m -o "$QA_DIR/artwork-unsupported-fixtures.o"
xcrun swiftc -swift-version 5 -parse-as-library -I"$QA_DIR/module" \
  -import-objc-header Tests/LocalAudioNativeArtwork/Fixtures.h Tests/LocalAudioNativeArtwork/Unsupported.swift \
  "$QA_DIR/artwork-adapter.o" "$QA_DIR/artwork-trace.o" "$QA_DIR/artwork-view-trace.o" "$QA_DIR/artwork-unsupported-fixtures.o" -o "$QA_DIR/native-artwork-unsupported-tests"
"$QA_DIR/native-artwork-unsupported-tests" 2>&1 | tee -a "${RUNNER_TEMP:-/tmp}/local-audio-result.txt"
xcrun clang -fobjc-arc -DEEVEE_ARTWORK_INVALID_REMOTE -c Tests/LocalAudioNativeArtwork/Fixtures.m -o "$QA_DIR/artwork-unsupported-remote.o"
xcrun swiftc -swift-version 5 -parse-as-library -I"$QA_DIR/module" \
  -import-objc-header Tests/LocalAudioNativeArtwork/Fixtures.h Tests/LocalAudioNativeArtwork/UnsupportedRemote.swift \
  "$QA_DIR/artwork-adapter.o" "$QA_DIR/artwork-trace.o" "$QA_DIR/artwork-view-trace.o" "$QA_DIR/artwork-unsupported-remote.o" -o "$QA_DIR/native-artwork-unsupported-remote-tests"
"$QA_DIR/native-artwork-unsupported-remote-tests" 2>&1 | tee -a "${RUNNER_TEMP:-/tmp}/local-audio-result.txt"
xcrun clang -fobjc-arc -DEEVEE_ARTWORK_INVALID_DISPLAY -c Tests/LocalAudioNativeArtwork/DisplayFixtures.m -o "$QA_DIR/artwork-unsupported-display.o"
xcrun clang -fobjc-arc -DEEVEE_ARTWORK_INVALID_DISPLAY -c Tests/LocalAudioNativeArtwork/ViewFixtures.m -o "$QA_DIR/artwork-unsupported-view.o"
xcrun swiftc -swift-version 5 -parse-as-library -I"$QA_DIR/module" \
  -import-objc-header Tests/LocalAudioNativeArtwork/Fixtures.h Tests/LocalAudioNativeArtwork/UnsupportedDisplay.swift \
  "$QA_DIR/artwork-adapter.o" "$QA_DIR/artwork-trace.o" "$QA_DIR/artwork-view-trace.o" "$QA_DIR/artwork-fixtures.o" \
  "$QA_DIR/artwork-unsupported-display.o" "$QA_DIR/artwork-unsupported-view.o" -o "$QA_DIR/native-artwork-unsupported-display-tests"
"$QA_DIR/native-artwork-unsupported-display-tests" 2>&1 | tee -a "${RUNNER_TEMP:-/tmp}/local-audio-result.txt"
