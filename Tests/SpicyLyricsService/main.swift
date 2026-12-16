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
    func set(trackId: String, lyrics: KaraokeLyricsDto) { self.lyrics = lyrics }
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
if failures > 0 { exit(1) }
