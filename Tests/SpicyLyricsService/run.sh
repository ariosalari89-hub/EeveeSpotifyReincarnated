#!/usr/bin/env bash
set -euo pipefail
TEST_BIN="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/spicy-service-tests"
LYRICS=Sources/EeveeSpotify/Lyrics
xcrun swiftc -swift-version 5 \
  "$LYRICS/Repositories/SpicyLyricsRepository.swift" \
  "$LYRICS/Repositories/SLObjPack.swift" \
  "$LYRICS/SpicyLyricsRequestConsumers.swift" \
  "$LYRICS/LyricsRequestGate.swift" "$LYRICS/LyricsDownloadHTTP.swift" \
  "$LYRICS/Models/LyricsLineDto.swift" "$LYRICS/Models/LyricsSearchQuery.swift" \
  "$LYRICS/Models/LyricsRomanizationStatus.swift" "$LYRICS/Models/LyricsError.swift" \
  "$LYRICS/Models/KaraokeLyricsDto.swift" "$LYRICS/Models/Settings/LyricsOptions.swift" \
  "$LYRICS/Protocols/LyricsRepository.swift" \
  Tests/SpicyLyricsService/main.swift -o "$TEST_BIN"
"$TEST_BIN"
