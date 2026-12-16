import Foundation

// Host boundaries: app localization, protobuf projection and playback publication.
// The repository, cache, request consumers and HTTP download policy are production code.
func writeDebugLog(_ message: String) {}
func eeveeLog(_ format: String, _ args: CVarArg...) {}
var spotifyAccessToken: String? = "fixture-spotify-token"
extension String {
    var localized: String { self }
    var lyricsNoteIfEmpty: String { isEmpty ? "♪" : self }
}
extension Array where Element == String { var canBeRomanized: Bool { false } }
extension UserDefaults { static let effectiveSpicyLyricsApiKey = "fixture-publishable-key" }
struct LyricsDto {
    var lines: [LyricsLineDto]
    var timeSynced: Bool
    var romanization: LyricsRomanizationStatus
    var providerCredit: String? = nil
}
final class KaraokeLyricsStore {
    static let shared = KaraokeLyricsStore()
    private(set) var lyrics: KaraokeLyricsDto?
    private(set) var publications = 0
    func set(trackId: String, lyrics: KaraokeLyricsDto) { self.lyrics = lyrics; publications += 1 }
}

final class ServiceFixture: URLProtocol {
    static let lock = NSLock()
    static var handler: (URLRequest) -> (Int, Data, [String: String]) = { _ in
        fatalError("Unexpected request")
    }
    static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        let (status, data, headers) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("spicy-service-\(UUID())")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
func repository(_ name: String) -> SpicyLyricsRepository {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ServiceFixture.self]
    return SpicyLyricsRepository(session: URLSession(configuration: configuration),
                                cacheDirectory: root.appendingPathComponent(name))
}
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}
let track = "0000000000000000000001"
let body: [String: Any] = [
    "id": track, "Type": "Syllable", "source": "spicy_lyrics", "EndTime": 4,
    "UploadAttribution": ["Maker": ["username": "Fixture maker", "url": "https://spicylyrics.org/u/fixture"]],
    "Content": [["Type": "Vocal", "OppositeAligned": true,
        "Lead": ["StartTime": 1, "EndTime": 4, "Syllables": [
            ["Text": "Some", "StartTime": 1, "EndTime": 1.4, "IsPartOfWord": true],
            ["Text": "thing", "StartTime": 1.4, "EndTime": 2, "IsPartOfWord": false],
            ["Text": "new", "StartTime": 2, "EndTime": 4, "IsPartOfWord": false]
        ]],
        "Background": [["StartTime": 1, "EndTime": 2, "Syllables": [
            ["Text": "echo", "StartTime": 1, "EndTime": 2, "IsPartOfWord": false]
        ]]]
    ]]
]
let response = try JSONSerialization.data(withJSONObject: ["Body": body, "Status": 200, "Type": "Success"])
ServiceFixture.handler = { request in
    // Reproduce the observed provider boundary: /query rejects external clients.
    guard request.url?.path == "/v1/lyrics/\(track)" else {
        return (418, Data(#"{"message":"Use the developer API"}"#.utf8), [:])
    }
    return (200, response, [:])
}
var failures = 0
do {
    let repo = repository("official")
    let received = try repo.rendererPayloadData(for: track)
    let decoded = try JSONSerialization.jsonObject(with: received) as! NSDictionary
    check(decoded.isEqual(to: body), "Official API lost timings, backing vocals or attribution")
    let request = ServiceFixture.requests.last!
    check(request.httpMethod == "GET", "Developer API requires GET")
    check(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-publishable-key", "Wrong provider credential")
    check(request.value(forHTTPHeaderField: "SpicyLyrics-WebAuth") == nil, "Spotify credential sent to lyrics provider")
    check(request.value(forHTTPHeaderField: "Origin") == nil, "Desktop browser impersonation retained")
    print("PASS official API feeds the lossless renderer")
} catch {
    fputs("FAIL official API: \(error)\n", stderr)
    failures += 1
}

// A payload saved by the previous release must retain numeric 0/1 timestamps.
let cacheDirectory = root.appendingPathComponent("previous-release")
let cached = repository("previous-release")
let payload = try JSONSerialization.data(withJSONObject: body)
let cache = try JSONSerialization.data(withJSONObject: [
    "schemaVersion": 2, "storedAt": Date().timeIntervalSince1970, "status": 200,
    "payload": payload.base64EncodedString(), "lyricsType": "Syllable", "entryCount": 1
])
try cache.write(to: cacheDirectory.appendingPathComponent("\(track).json"))
let options = LyricsOptions(romanization: false, lrclibUrl: "https://127.0.0.1/api",
                           geniusFallback: false, showFallbackReasons: false, hideOnError: false)
do {
    let result = try cached.getLyrics(LyricsSearchQuery(title: "Fixture", primaryArtist: "Fixture", spotifyTrackId: track), options: options)
    if result.lines.first?.offsetMs != 1000 {
        fputs("FAIL cached numeric timestamp 1 was lost\n", stderr)
        failures += 1
    } else {
        print("PASS previous-release cached timestamps remain numeric")
    }
} catch {
    fputs("FAIL previous-release cache: \(error)\n", stderr)
    failures += 1
}
func verify(_ name: String, _ body: () throws -> Bool) {
    do {
        if try body() { print("PASS \(name)") }
        else { fputs("FAIL \(name)\n", stderr); failures += 1 }
    } catch { fputs("FAIL \(name): \(error)\n", stderr); failures += 1 }
}
func query(_ id: String = track) -> LyricsSearchQuery {
    LyricsSearchQuery(title: "Fixture", primaryArtist: "Fixture", spotifyTrackId: id)
}
verify("native lyrics publish joined syllables with original timing and source") {
    let result = try cached.getLyrics(query(), options: options)
    guard let karaoke = KaraokeLyricsStore.shared.lyrics else { return false }
    return result.lines.first?.content == "Something new"
        && karaoke.lines.first?.syllables.map(\.text) == ["Some", "thing", "new"]
        && karaoke.lines.first?.syllables.map(\.startMs) == [1000, 1400, 2000]
        && karaoke.makerName == "Fixture maker"
        && result.providerCredit?.contains("Fixture maker") == true
}
verify("offline download saves timing without changing current playback lyrics") {
    let before = KaraokeLyricsStore.shared.publications
    return try LyricsDownloadHTTP.perform(isCancelled: { false }) {
        _ = try cached.getLyrics(query(), options: options)
        guard let saved = LyricsDownloadHTTP.downloadedKaraoke else { return false }
        let restored = try JSONDecoder().decode(KaraokeLyricsDto.self, from: JSONEncoder().encode(saved))
        let restoredBody = try JSONSerialization.jsonObject(with: restored.rendererData ?? Data()) as? NSDictionary
        return restoredBody?.isEqual(to: body) == true && saved.lines.first?.syllables.count == 3
            && KaraokeLyricsStore.shared.publications == before
    }
}
verify("line lyrics use one official request and keep native line timing") {
    let line: [String: Any] = ["id": track, "Type": "Line", "source": "apple_music",
        "Content": [["Type": "Vocal", "Lead": ["Text": "Line fixture", "StartTime": 1, "EndTime": 4]]]]
    let data = try JSONSerialization.data(withJSONObject: ["Body": line])
    ServiceFixture.handler = { _ in (200, data, [:]) }
    let count = ServiceFixture.requests.count
    let dto = try repository("line").getLyrics(query(), options: options)
    return dto.lines.first?.content == "Line fixture" && dto.lines.first?.offsetMs == 1000
        && ServiceFixture.requests.count == count + 1 && dto.providerCredit == "Apple Music"
}
verify("static Content format stays untimed") {
    let data = try JSONSerialization.data(withJSONObject: ["Body": ["Type": "Static", "Content": [
        ["Type": "Vocal", "Lead": ["Text": "Static fixture"]]
    ]]])
    ServiceFixture.handler = { _ in (200, data, [:]) }
    let dto = try repository("static").getLyrics(query(), options: options)
    return dto.lines.first?.content == "Static fixture" && !dto.timeSynced
}
verify("invalid track IDs never reach the provider") {
    let before = ServiceFixture.requests.count
    do { _ = try repository("invalid").rendererPayloadData(for: "../bad"); return false }
    catch { return ServiceFixture.requests.count == before }
}
verify("download server failures remain retryable instead of becoming missing lyrics") {
    ServiceFixture.handler = { _ in (500, Data(), [:]) }
    do {
        _ = try LyricsDownloadHTTP.perform(isCancelled: { false }) {
            try repository("server-error").getLyrics(query(), options: options)
        }
        return false
    } catch let error as LyricsProviderHTTPError { return error.status == 500 }
    catch { return false }
}
verify("refresh failures and lower-quality answers preserve synced lyrics") {
    let repo = repository("refresh")
    ServiceFixture.handler = { _ in (200, response, [:]) }
    let original = try repo.rendererPayloadData(for: track)
    let staticData = try JSONSerialization.data(withJSONObject: ["Type": "Static", "Lines": [["Text": "Short fallback"]]])
    for (status, data) in [(200, staticData), (500, Data()), (404, Data())] {
        ServiceFixture.handler = { _ in (status, data, [:]) }
        let refreshed = try repo.rendererPayloadData(for: track, forceRefresh: true)
        if refreshed != original { return false }
    }
    return true
}
for status in [401, 403, 404, 500, 503, 429] {
    verify("HTTP \(status) has the correct retry and missing-song cache behavior") {
        let repo = repository("status-\(status)")
        let before = ServiceFixture.requests.count
        ServiceFixture.handler = { _ in (status, Data(), ["Retry-After": "60"]) }
        for _ in 0..<2 {
            do { _ = try repo.rendererPayloadData(for: track); return false }
            catch {
                let message = SpicyLyricsRepository.failureMessage(for: error)
                if status == 404 && !message.contains("No lyrics") { return false }
                if [401, 403].contains(status) && !message.contains("API key") { return false }
                if status != 404, case LyricsError.noSuchSong = error { return false }
            }
        }
        return ServiceFixture.requests.count == before + (status == 404 ? 1 : 2)
    }
}
verify("a cached document for another track is replaced before display") {
    let repo = repository("wrong-track")
    let directory = root.appendingPathComponent("wrong-track")
    var wrong = body
    wrong["id"] = "0000000000000000000002"
    let wrongData = try JSONSerialization.data(withJSONObject: wrong)
    let envelope = try JSONSerialization.data(withJSONObject: [
        "schemaVersion": 2, "storedAt": Date().timeIntervalSince1970, "status": 200,
        "payload": wrongData.base64EncodedString(), "lyricsType": "Syllable", "entryCount": 1
    ])
    try envelope.write(to: directory.appendingPathComponent("\(track).json"))
    ServiceFixture.handler = { _ in (200, response, [:]) }
    let data = try repo.rendererPayloadData(for: track)
    let document = try JSONSerialization.jsonObject(with: data) as? NSDictionary
    return document?.isEqual(to: body) == true
}
verify("old offline sidecars still decode without a renderer document") {
    let old = Data(#"{"lines":[],"songWriters":[],"providerCode":"spicy_lyrics"}"#.utf8)
    return try JSONDecoder().decode(KaraokeLyricsDto.self, from: old).rendererData == nil
}
if failures > 0 { exit(1) }
