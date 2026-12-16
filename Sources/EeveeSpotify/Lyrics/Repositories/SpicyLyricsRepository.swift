import Foundation
import CoreFoundation

private enum SpicyLyricsServiceError: Error {
    case cancelled
    case queued(TimeInterval?)
    case rateLimited
    case transportStatus(Int, TimeInterval?)
}

private enum SpicyLyricsPayloadFidelity: Int, Codable {
    case unavailable = 0
    case staticLyrics = 1
    case line = 2
    case syllable = 3

    init(type: String) {
        switch type.lowercased() {
        case "syllable": self = .syllable
        case "line": self = .line
        case "static": self = .staticLyrics
        default: self = .unavailable
        }
    }
}

private struct SpicyLyricsRendererCacheEnvelope: Codable {
    let schemaVersion: Int
    let storedAt: TimeInterval
    let status: Int
    let payload: Data?
    let lyricsType: String?
    let entryCount: Int?
}

private struct SpicyLyricsResolvedPayload {
    let rendererData: Data
    let dto: LyricsDto
    let type: String
    let fidelity: SpicyLyricsPayloadFidelity
    let entryCount: Int
    let karaoke: KaraokeLyricsDto
}

private final class SpicyLyricsInFlightRequest {
    let completion = DispatchGroup()
    let consumers = SpicyLyricsRequestConsumers()
    var payload: SpicyLyricsResolvedPayload?
    var error: Error?

    init() {
        completion.enter()
    }
}

// The developer API returns the same lossless timing document consumed by
// the renderer. Spotify account credentials are never needed for this request.
class SpicyLyricsRepository: LyricsRepository {

    static let shared = SpicyLyricsRepository()
    init(session: URLSession? = nil, cacheDirectory: URL? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest  = 15
        config.timeoutIntervalForResource = 15
        config.allowsExpensiveNetworkAccess   = true
        config.allowsConstrainedNetworkAccess = true
        config.waitsForConnectivity = false
        self.session = session ?? URLSession(configuration: config)

        let defaultDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("EeveeSpotify", isDirectory: true)
                .appendingPathComponent("SpicyLyrics", isDirectory: true)
        if let directory = cacheDirectory ?? defaultDirectory {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
                self.rendererCacheDirectory = directory
            } catch {
                self.rendererCacheDirectory = nil
                writeDebugLog("[SpicyLyrics] Could not create persistent cache: \(error)")
            }
        } else {
            self.rendererCacheDirectory = nil
        }

        pruneExpiredRendererCache()
    }

    private let session: URLSession
    private let rendererCacheDirectory: URL?
    private let rendererCacheLock = NSLock()
    private var rendererPayloadCache: [String: SpicyLyricsRendererCacheEnvelope] = [:]
    private let inFlightLock = NSLock()
    private var inFlightRequests: [String: SpicyLyricsInFlightRequest] = [:]

    static let providerName = "Spicy Lyrics"
    private static let apiUrl = "https://api.spicylyrics.org/v1/lyrics/"
    private static let rendererCacheSchemaVersion = 2
    private static let rendererCacheLifetime: TimeInterval = 3 * 24 * 60 * 60
    // Static is a valid final result for some songs, but the service can also
    // briefly return it while a timed AML payload is becoming available. Keep
    // it only long enough to prevent an immediate duplicate attachment from
    // repeating a request while the provider's generated answer settles.
    private static let staticRendererCacheLifetime: TimeInterval = 30
    private static let maximumMemoryCacheEntries = 32

    // MARK: - Lossless payload cache

    private func rendererCacheURL(for trackId: String) -> URL? {
        guard let rendererCacheDirectory,
              let safeName = trackId.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              !safeName.isEmpty else { return nil }
        return rendererCacheDirectory.appendingPathComponent("\(safeName).json", isDirectory: false)
    }

    private func isCurrent(_ envelope: SpicyLyricsRendererCacheEnvelope, now: TimeInterval) -> Bool {
        let lifetime = envelope.lyricsType.map {
            SpicyLyricsPayloadFidelity(type: $0) == .staticLyrics
                ? Self.staticRendererCacheLifetime
                : Self.rendererCacheLifetime
        } ?? Self.rendererCacheLifetime
        return envelope.schemaVersion == Self.rendererCacheSchemaVersion
            && envelope.storedAt <= now
            && now - envelope.storedAt < lifetime
            && (envelope.status == 404 || (envelope.status == 200 && envelope.payload != nil))
    }

    private func cachedRendererPayload(for trackId: String) throws -> Data? {
        let now = Date().timeIntervalSince1970
        rendererCacheLock.lock()
        defer { rendererCacheLock.unlock() }

        var envelope = rendererPayloadCache[trackId]
        if envelope == nil,
           let url = rendererCacheURL(for: trackId),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(SpicyLyricsRendererCacheEnvelope.self, from: data) {
            envelope = decoded
        }

        guard let envelope else { return nil }
        guard isCurrent(envelope, now: now) else {
            rendererPayloadCache.removeValue(forKey: trackId)
            if let url = rendererCacheURL(for: trackId) {
                try? FileManager.default.removeItem(at: url)
            }
            return nil
        }

        rendererPayloadCache[trackId] = envelope
        if envelope.status == 404 { throw LyricsError.noSuchSong }
        return envelope.payload
    }

    private func storeRendererCache(
        status: Int,
        payload: Data?,
        lyricsType: String? = nil,
        entryCount: Int? = nil,
        for trackId: String
    ) -> Data? {
        let incoming = SpicyLyricsRendererCacheEnvelope(
            schemaVersion: Self.rendererCacheSchemaVersion,
            storedAt: Date().timeIntervalSince1970,
            status: status,
            payload: payload,
            lyricsType: lyricsType,
            entryCount: entryCount
        )

        rendererCacheLock.lock()
        var existing = rendererPayloadCache[trackId]
        if existing == nil,
           let url = rendererCacheURL(for: trackId),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(SpicyLyricsRendererCacheEnvelope.self, from: data),
           isCurrent(decoded, now: Date().timeIntervalSince1970) {
            existing = decoded
        }

        let envelope: SpicyLyricsRendererCacheEnvelope
        if let existing,
           existing.status == 200,
           (incoming.status == 404
            || (incoming.status == 200 && isHigherQuality(existing, than: incoming))) {
            envelope = existing
            writeDebugLog(
                "[SpicyLyrics] Kept higher-quality \(existing.lyricsType ?? "unknown") cache "
                + "instead of status=\(incoming.status) "
                + "type=\(incoming.lyricsType ?? "unknown") for \(trackId)"
            )
        } else {
            envelope = incoming
        }

        rendererPayloadCache[trackId] = envelope
        if rendererPayloadCache.count > Self.maximumMemoryCacheEntries,
           let oldest = rendererPayloadCache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            rendererPayloadCache.removeValue(forKey: oldest)
        }
        if let url = rendererCacheURL(for: trackId),
           let encoded = try? JSONEncoder().encode(envelope) {
            do {
                try encoded.write(to: url, options: .atomic)
            } catch {
                writeDebugLog("[SpicyLyrics] Could not persist cache for \(trackId): \(error)")
            }
        }
        rendererCacheLock.unlock()
        return envelope.payload
    }

    private func isHigherQuality(
        _ lhs: SpicyLyricsRendererCacheEnvelope,
        than rhs: SpicyLyricsRendererCacheEnvelope
    ) -> Bool {
        let lhsFidelity = SpicyLyricsPayloadFidelity(type: lhs.lyricsType ?? "")
        let rhsFidelity = SpicyLyricsPayloadFidelity(type: rhs.lyricsType ?? "")
        if lhsFidelity != rhsFidelity { return lhsFidelity.rawValue > rhsFidelity.rawValue }
        let lhsEntries = lhs.entryCount ?? 0
        let rhsEntries = rhs.entryCount ?? 0
        if lhsEntries != rhsEntries { return lhsEntries > rhsEntries }
        return (lhs.payload?.count ?? 0) > (rhs.payload?.count ?? 0)
    }

    @discardableResult
    private func cacheRendererPayload(
        _ payload: SpicyLyricsResolvedPayload,
        for trackId: String
    ) -> Data? {
        storeRendererCache(
            status: 200,
            payload: payload.rendererData,
            lyricsType: payload.type,
            entryCount: payload.entryCount,
            for: trackId
        )
    }

    private func cacheMissingLyrics(for trackId: String) {
        _ = storeRendererCache(status: 404, payload: nil, for: trackId)
    }

    private func removeRendererCache(for trackId: String) {
        rendererCacheLock.lock()
        rendererPayloadCache.removeValue(forKey: trackId)
        if let url = rendererCacheURL(for: trackId) {
            try? FileManager.default.removeItem(at: url)
        }
        rendererCacheLock.unlock()
    }

    private func pruneExpiredRendererCache() {
        guard let rendererCacheDirectory,
              let files = try? FileManager.default.contentsOfDirectory(
                at: rendererCacheDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              ) else { return }
        let now = Date().timeIntervalSince1970
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let envelope = try? JSONDecoder().decode(
                    SpicyLyricsRendererCacheEnvelope.self,
                    from: data
                  ),
                  isCurrent(envelope, now: now) else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
        }
    }

    // MARK: - Network

    private func performNetworkQuery(trackId: String) throws -> Data {
        guard let url = URL(string: Self.apiUrl + trackId) else {
            throw LyricsError.decodingError
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(UserDefaults.effectiveSpicyLyricsApiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("EeveeSpotify", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let semaphore = DispatchSemaphore(value: 0)
        var responseData: Data?
        var responseError: Error?
        var urlResponse: HTTPURLResponse?

        let task = session.dataTask(with: request) { data, response, error in
            responseData = data
            responseError = error
            urlResponse = response as? HTTPURLResponse
            semaphore.signal()
        }
        try LyricsDownloadHTTP.start(task)
        try LyricsDownloadHTTP.wait(semaphore, task: task, accepting: [401, 403, 404])

        if let error = responseError {
            writeDebugLog("[SpicyLyrics] Network error for \(trackId): \(error)")
            throw error
        }
        guard let data = responseData else {
            writeDebugLog("[SpicyLyrics] No data for \(trackId)")
            throw LyricsError.decodingError
        }
        let statusCode = urlResponse?.statusCode ?? 0
        let retryAfter = Self.retryAfter(from: urlResponse?.value(forHTTPHeaderField: "Retry-After"))
        writeDebugLog("[SpicyLyrics] Transport status \(statusCode), \(data.count) bytes for \(trackId)")
        guard (200 ..< 300).contains(statusCode) else {
            if statusCode == 401 || statusCode == 403 {
                throw LyricsError.invalidSpicyKey
            }
            if statusCode == 404 { throw LyricsError.noSuchSong }
            if statusCode == 503 { throw SpicyLyricsServiceError.queued(retryAfter) }
            if statusCode == 429 { throw SpicyLyricsServiceError.rateLimited }
            throw SpicyLyricsServiceError.transportStatus(statusCode, retryAfter)
        }
        return data
    }

    private static func retryAfter(from header: String?) -> TimeInterval? {
        guard let header, !header.isEmpty else { return nil }
        if let seconds = Double(header), seconds > 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        guard let date = formatter.date(from: header) else { return nil }
        let interval = date.timeIntervalSinceNow
        return interval > 0 ? interval : nil
    }

    // MARK: - Parse

    private func decodeNetworkResponse(
        _ data: Data,
        trackId: String
    ) throws -> SpicyLyricsResolvedPayload {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = (json["Body"] ?? json) as? [String: Any] else {
            throw LyricsError.decodingError
        }
        if let responseID = body["id"] as? String, responseID != trackId {
            throw LyricsError.trackMismatch
        }
        let rendererData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return try makeResolvedPayload(
            rendererValue(from: body, depth: 0),
            rendererData: rendererData,
            trackId: trackId,
            origin: "network"
        )
    }

    private func decodeRendererPayload(
        _ data: Data,
        trackId: String
    ) throws -> SpicyLyricsResolvedPayload {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            writeDebugLog("[SpicyLyrics] Invalid cached renderer JSON for \(trackId): \(error)")
            throw LyricsError.decodingError
        }

        let packed = try rendererValue(from: raw, depth: 0)
        return try makeResolvedPayload(
            packed,
            rendererData: data,
            trackId: trackId,
            origin: "cache"
        )
    }

    private func makeResolvedPayload(
        _ packed: SLObjPackValue,
        rendererData: Data,
        trackId: String,
        origin: String
    ) throws -> SpicyLyricsResolvedPayload {
        if let responseID = packed["id"]?.stringValue, responseID != trackId {
            throw LyricsError.trackMismatch
        }
        guard let type = packed["Type"]?.stringValue else {
            writeDebugLog("[SpicyLyrics] Missing Type in \(origin) payload for \(trackId)")
            throw LyricsError.decodingError
        }

        let contentCount = packed["Content"]?.arrayValue?.count
            ?? packed["Lines"]?.arrayValue?.count
            ?? 0
        let source = packed["source"]?.stringValue ?? "unknown"
        writeDebugLog(
            "[SpicyLyrics] Lyrics type=\(type), source=\(source), entries=\(contentCount), "
            + "origin=\(origin) for \(trackId)"
        )

        var dto: LyricsDto
        switch type {
        case "Syllable": dto = parseSyllableLyrics(packed)
        case "Line": dto = parseLineLyrics(packed)
        case "Static": dto = parseStaticLyrics(packed)
        default:
            writeDebugLog("[SpicyLyrics] Unknown type '\(type)' for \(trackId)")
            throw LyricsError.decodingError
        }

        dto.providerCredit = Self.providerCredit(packed)
        return SpicyLyricsResolvedPayload(
            rendererData: rendererData,
            dto: dto,
            type: type,
            fidelity: SpicyLyricsPayloadFidelity(type: type),
            entryCount: contentCount,
            karaoke: makeKaraoke(packed, rendererData: rendererData)
        )
    }

    private func rendererValue(from raw: Any, depth: Int) throws -> SLObjPackValue {
        guard depth <= 128 else { throw LyricsError.decodingError }
        switch raw {
        case is NSNull:
            return .null
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() { return .bool(value.boolValue) }
            let number = value.doubleValue
            guard number.isFinite else { throw LyricsError.decodingError }
            return .number(number)
        case let value as String:
            return .string(value)
        case let values as [Any]:
            guard values.count <= 100_000 else { throw LyricsError.decodingError }
            return .array(try values.map { try rendererValue(from: $0, depth: depth + 1) })
        case let values as [String: Any]:
            guard values.count <= 10_000 else { throw LyricsError.decodingError }
            var result = [String: SLObjPackValue]()
            result.reserveCapacity(values.count)
            for (key, value) in values {
                result[key] = try rendererValue(from: value, depth: depth + 1)
            }
            return .object(result)
        default:
            throw LyricsError.decodingError
        }
    }

    // MARK: Syllable lyrics

    private func parseSyllableLyrics(_ root: SLObjPackValue) -> LyricsDto {
        guard let content = root["Content"]?.arrayValue else { return emptyDto() }

        var lines        = [LyricsLineDto]()
        var hasRomanized = root["HasTransliterations"]?.boolValue ?? false

        for entry in content {
            guard entry["Type"]?.stringValue == "Vocal",
                  let lead = entry["Lead"] else { continue }

            let lineText: String
            if let syllables = lead["Syllables"]?.arrayValue, !syllables.isEmpty {
                // Real client rule (Syllable.ts): IsPartOfWord marks a syllable
                // that joins the *next* syllable. The old parser read the flag in
                // the opposite direction, producing "A ny" and "fanta sy" on a
                // broad class of otherwise-valid karaoke payloads.
                var text = ""
                for (index, syllable) in syllables.enumerated() {
                    guard let syllableText = syllable["Text"]?.stringValue else { continue }
                    let previousJoinsCurrent = index > 0
                        && (syllables[index - 1]["IsPartOfWord"]?.boolValue ?? false)
                    let startsWithPunctuation = syllableText.first.map {
                        ",.;:!?%)]}\u{2019}\u{201D}".contains($0)
                    } ?? false
                    if !text.isEmpty && !previousJoinsCurrent && !startsWithPunctuation {
                        text += " "
                    }
                    text += syllableText
                }
                lineText = text
                if syllables.contains(where: { ($0["TransliteratedText"]?.stringValue ?? "").isEmpty == false }) {
                    hasRomanized = true
                }
            } else if let text = lead["Text"]?.stringValue {
                lineText = text
            } else {
                continue
            }

            if (lead["TransliteratedText"]?.stringValue ?? "").isEmpty == false { hasRomanized = true }

            let offsetMs = lead["StartTime"]?.doubleValue.map { Int($0 * 1000) }
            lines.append(LyricsLineDto(content: lineText.lyricsNoteIfEmpty, offsetMs: offsetMs))
        }

        let romanization: LyricsRomanizationStatus = hasRomanized
            ? .romanized
            : (lines.map(\.content).canBeRomanized ? .canBeRomanized : .original)

        return LyricsDto(lines: lines, timeSynced: true, romanization: romanization)
    }

    // MARK: Line lyrics

    private func parseLineLyrics(_ root: SLObjPackValue) -> LyricsDto {
        guard let content = root["Content"]?.arrayValue else { return emptyDto() }

        var lines        = [LyricsLineDto]()
        let hasRomanized = root["HasTransliterations"]?.boolValue ?? false

        for entry in content {
            guard entry["Type"]?.stringValue == "Vocal" else { continue }
            let text      = entry["Lead"]?["Text"]?.stringValue ?? entry["Text"]?.stringValue ?? ""
            let startTime = entry["Lead"]?["StartTime"]?.doubleValue ?? entry["StartTime"]?.doubleValue
            lines.append(LyricsLineDto(content: text.lyricsNoteIfEmpty, offsetMs: startTime.map { Int($0 * 1000) }))
        }

        let romanization: LyricsRomanizationStatus = hasRomanized
            ? .romanized
            : (lines.map(\.content).canBeRomanized ? .canBeRomanized : .original)

        return LyricsDto(lines: lines, timeSynced: true, romanization: romanization)
    }

    // MARK: Static lyrics

    private func parseStaticLyrics(_ root: SLObjPackValue) -> LyricsDto {
        let rawLines = root["Lines"]?.arrayValue ?? (root["Content"]?.arrayValue ?? []).filter {
            $0["Type"]?.stringValue == "Vocal"
        }
        let lines = rawLines.compactMap { entry -> LyricsLineDto? in
            guard let text = entry["Lead"]?["Text"]?.stringValue ?? entry["Text"]?.stringValue else { return nil }
            return LyricsLineDto(content: text.lyricsNoteIfEmpty, offsetMs: nil)
        }
        let romanization: LyricsRomanizationStatus = lines.map(\.content).canBeRomanized
            ? .canBeRomanized : .original
        return LyricsDto(lines: lines, timeSynced: false, romanization: romanization)
    }

    private func emptyDto() -> LyricsDto {
        LyricsDto(lines: [], timeSynced: false, romanization: .original)
    }

    private static func providerCredit(_ root: SLObjPackValue) -> String {
        switch root["source"]?.stringValue {
        case "apple_music": return "Apple Music"
        case "spicy_lyrics":
            var parts = [providerName]
            let attribution = root["UploadAttribution"]
            for (role, label) in [("Maker", "lyrics_made_by"), ("Uploader", "lyrics_uploaded_by")] {
                if let name = attribution?[role]?["username"]?.stringValue, !name.isEmpty {
                    parts.append("\(label.localized) \(name)")
                }
            }
            return parts.joined(separator: " · ")
        default: return "Unknown source"
        }
    }

    private func makeKaraoke(_ root: SLObjPackValue, rendererData: Data) -> KaraokeLyricsDto {
        let lines: [KaraokeLineDto] = (root["Content"]?.arrayValue ?? []).compactMap { entry in
            guard entry["Type"]?.stringValue == "Vocal" else { return nil }
            let lead = entry["Lead"] ?? entry
            let start = lead["StartTime"]?.doubleValue.map { Int($0 * 1000) } ?? 0
            let end = lead["EndTime"]?.doubleValue.map { Int($0 * 1000) } ?? start
            let syllables: [KaraokeSyllableDto]
            if let raw = lead["Syllables"]?.arrayValue, !raw.isEmpty {
                syllables = raw.compactMap { syllable in
                    guard let text = syllable["Text"]?.stringValue else { return nil }
                    let syllableStart = syllable["StartTime"]?.doubleValue.map { Int($0 * 1000) } ?? start
                    return KaraokeSyllableDto(text: text, startMs: syllableStart,
                        endMs: syllable["EndTime"]?.doubleValue.map { Int($0 * 1000) } ?? syllableStart,
                        isPartOfWord: syllable["IsPartOfWord"]?.boolValue ?? false)
                }
            } else {
                syllables = (lead["Text"]?.stringValue ?? "").split(separator: " ").map {
                    KaraokeSyllableDto(text: String($0), startMs: start, endMs: start, isPartOfWord: false)
                }
            }
            guard !syllables.isEmpty else { return nil }
            return KaraokeLineDto(syllables: syllables, startMs: start, endMs: end)
        }
        let attribution = root["UploadAttribution"]
        return KaraokeLyricsDto(lines: lines,
            songWriters: root["SongWriters"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            providerCode: root["source"]?.stringValue,
            providerName: root["source"]?.stringValue == "apple_music" ? "Apple Music" : Self.providerName,
            uploaderName: attribution?["Uploader"]?["username"]?.stringValue,
            uploaderUrl: attribution?["Uploader"]?["url"]?.stringValue,
            makerName: attribution?["Maker"]?["username"]?.stringValue,
            makerUrl: attribution?["Maker"]?["url"]?.stringValue,
            rendererData: rendererData)
    }

    // MARK: - LyricsRepository

    private func resolvedPayload(
        for trackId: String,
        forceRefresh: Bool,
        shouldContinue: @escaping () -> Bool
    ) throws -> SpicyLyricsResolvedPayload {
        var preservedPayload: SpicyLyricsResolvedPayload?
        if forceRefresh {
            // A manual retry asks the network for a better answer; it does not
            // authorize a transient 404/Static response to destroy a working
            // Line/Syllable payload. Keep the last decodable response until a
            // successful fetch has passed the same fidelity comparator.
            if let cached = try? cachedRendererPayload(for: trackId) {
                preservedPayload = try? decodeRendererPayload(cached, trackId: trackId)
            }
        } else if let cached = try cachedRendererPayload(for: trackId) {
            do {
                let payload = try decodeRendererPayload(cached, trackId: trackId)
                writeDebugLog(
                    "[SpicyLyrics] Lossless \(payload.type) cache hit for \(trackId)"
                )
                return payload
            } catch {
                writeDebugLog("[SpicyLyrics] Discarding unreadable cache for \(trackId)")
                removeRendererCache(for: trackId)
            }
        }

        let request: SpicyLyricsInFlightRequest
        let isLeader: Bool
        let consumerID: UUID
        inFlightLock.lock()
        if let current = inFlightRequests[trackId], let id = current.consumers.add(shouldContinue) {
            request = current
            consumerID = id
            isLeader = false
        } else {
            request = SpicyLyricsInFlightRequest()
            consumerID = request.consumers.add(shouldContinue)!
            inFlightRequests[trackId] = request
            isLeader = true
        }
        inFlightLock.unlock()
        defer { request.consumers.remove(consumerID) }

        if !isLeader {
            writeDebugLog("[SpicyLyrics] Joined in-flight request for \(trackId)")
            while request.completion.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
                guard shouldContinue() else { throw SpicyLyricsServiceError.cancelled }
            }
            inFlightLock.lock()
            let payload = request.payload
            let error = request.error
            inFlightLock.unlock()
            if let payload { return payload }
            throw error ?? LyricsError.unknownError
        }

        do {
            let fetched = try fetchBestRemotePayload(
                trackId: trackId,
                shouldContinue: { request.consumers.shouldContinue }
            )
            var selected = fetched
            if let selectedData = cacheRendererPayload(fetched, for: trackId),
               selectedData != fetched.rendererData {
                do {
                    selected = try decodeRendererPayload(selectedData, trackId: trackId)
                } catch {
                    removeRendererCache(for: trackId)
                    _ = cacheRendererPayload(fetched, for: trackId)
                    selected = fetched
                }
            }
            finishInFlight(request, trackId: trackId, payload: selected, error: nil)
            return selected
        } catch {
            if let preservedPayload {
                writeDebugLog(
                    "[SpicyLyrics] Refresh failed; retained \(preservedPayload.type) for \(trackId)"
                )
                finishInFlight(
                    request,
                    trackId: trackId,
                    payload: preservedPayload,
                    error: nil
                )
                return preservedPayload
            }
            if let lyricsError = error as? LyricsError,
               case .noSuchSong = lyricsError {
                cacheMissingLyrics(for: trackId)
            }
            finishInFlight(request, trackId: trackId, payload: nil, error: error)
            throw error
        }
    }

    private func finishInFlight(
        _ request: SpicyLyricsInFlightRequest,
        trackId: String,
        payload: SpicyLyricsResolvedPayload?,
        error: Error?
    ) {
        inFlightLock.lock()
        request.payload = payload
        request.error = error
        if let current = inFlightRequests[trackId], current === request {
            inFlightRequests.removeValue(forKey: trackId)
        }
        inFlightLock.unlock()
        request.completion.leave()
    }

    private func fetchBestRemotePayload(
        trackId: String,
        shouldContinue: () -> Bool
    ) throws -> SpicyLyricsResolvedPayload {
        // The official endpoint already selects its best available document.
        // Later refreshes still pass through the quality-preserving cache.
        try fetchRemotePayload(trackId: trackId, shouldContinue: shouldContinue)
    }

    private func fetchRemotePayload(
        trackId: String,
        shouldContinue: () -> Bool
    ) throws -> SpicyLyricsResolvedPayload {
        var queuedAttempt = 0

        while shouldContinue() {
            do {
                let response = try performNetworkQuery(trackId: trackId)
                return try decodeNetworkResponse(response, trackId: trackId)
            } catch SpicyLyricsServiceError.queued(let retryAfter) {
                guard queuedAttempt < 5 else { throw SpicyLyricsServiceError.queued(retryAfter) }
                let delay = max(retryAfter ?? 0, min(10, 2 * pow(1.5, Double(queuedAttempt))))
                // A longer server delay belongs to a later user retry.
                guard delay <= 30 else { throw SpicyLyricsServiceError.queued(retryAfter) }
                queuedAttempt += 1
                writeDebugLog(
                    "[SpicyLyrics] \(trackId) queued; retry \(queuedAttempt) in \(delay)s"
                )
                try waitForRetry(delay, shouldContinue: shouldContinue)
            }
        }

        throw SpicyLyricsServiceError.cancelled
    }

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        let trackId = query.spotifyTrackId
        guard trackId.range(of: "^[A-Za-z0-9]{22}$", options: .regularExpression) != nil else {
            throw LyricsError.noSuchSong
        }
        let payload = try resolvedPayload(for: trackId, forceRefresh: false, shouldContinue: { true })
        if LyricsDownloadHTTP.isDownloading {
            LyricsDownloadHTTP.downloadedKaraoke = payload.karaoke
        } else if payload.dto.timeSynced {
            KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: payload.karaoke)
        }
        return payload.dto
    }

    /// Returns the lossless Spicy Lyrics payload used by the local full-screen
    /// renderer. Timed payloads and 404s use the desktop three-day lifetime;
    /// Static payloads expire quickly because a timed AML response may become
    /// available moments later. A queued HTTP 503 response gets at most five
    /// retries, respects Retry-After, and is never cached as a missing song.
    /// This intentionally contains no Spotify access token.
    func rendererPayloadData(
        for trackId: String,
        forceRefresh: Bool = false,
        shouldContinue: @escaping () -> Bool = { true }
    ) throws -> Data {
        guard trackId.range(of: "^[A-Za-z0-9]{22}$", options: .regularExpression) != nil else {
            throw LyricsError.noSuchSong
        }

        return try resolvedPayload(
            for: trackId,
            forceRefresh: forceRefresh,
            shouldContinue: shouldContinue
        ).rendererData
    }

    private func waitForRetry(
        _ delay: TimeInterval,
        shouldContinue: () -> Bool
    ) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + delay
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard shouldContinue() else { throw SpicyLyricsServiceError.cancelled }
            Thread.sleep(forTimeInterval: min(0.1, max(0, deadline - ProcessInfo.processInfo.systemUptime)))
        }
    }

    static func failureMessage(for error: Error) -> String {
        if let lyricsError = error as? LyricsError {
            switch lyricsError {
            case .invalidSpicyKey: return "The Spicy Lyrics API key was rejected. Check Lyrics settings."
            case .noSuchSong: return "No lyrics are available for this song yet."
            default: break
            }
        }
        if let transport = error as? URLError, transport.code == .notConnectedToInternet {
            return "You're offline and this song's lyrics haven't been saved."
        }
        if let service = error as? SpicyLyricsServiceError {
            switch service {
            case .queued: return "Lyrics are still being prepared. Try again shortly."
            case .rateLimited: return "Spicy Lyrics is receiving too many requests. Try again shortly."
            default: break
            }
        }
        return "Lyrics are temporarily unavailable. Try again."
    }
}
