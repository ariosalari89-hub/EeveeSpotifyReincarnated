import Foundation
import MediaPlayer
import UIKit
import EeveeSpotifyC

// Spotify is the external boundary. Compile the shipping bridge and clock;
// supply the verified Objective-C state/track selectors, not a second bridge.
var statefulPlayer: StatefulPlayerImplementation?
var capturedTrackTitle: String?
var capturedArtistName: String?
var capturedTrackId: String?
var spotifyAccessToken: String?
func writeDebugLog(_ message: String) { print(message) }
final class SponsorBlockSkipper {
    static let shared = SponsorBlockSkipper()
    func processStateChange(player: AnyObject, state: AnyObject) {}
}

@objc final class MetadataTrack: NSObject {
    @objc dynamic var URI: NSURL
    @objc dynamic var metadata: [String: String]
    @objc var trackTitle: String { metadata["title"] ?? "" }
    @objc var artistName: String { metadata["artist_name"] ?? "" }
    @objc var albumTitle: String { metadata["album_title"] ?? "" }
    init(id: String, metadata: [String: String]) {
        self.URI = NSURL(string: "spotify:track:\(id)")!
        self.metadata = metadata
    }
}

@objc final class MetadataOptions: NSObject {
    @objc dynamic var shufflingContext = false
}

@objc final class MetadataRestrictions: NSObject {
    @objc dynamic var disallowSkippingToNextTrack = false
    @objc dynamic var disallowSkippingToPreviousTrack = false
    @objc dynamic var disallowPausing = false
    @objc dynamic var disallowResuming = false
}
@objc final class MetadataState: NSObject {
    @objc dynamic var restrictions = MetadataRestrictions()
    @objc dynamic var track: MetadataTrack
    @objc dynamic var position: Double = 62
    @objc dynamic var duration: Double = 221
    @objc dynamic var isPlaying = true
    @objc dynamic var isPaused = false
    @objc dynamic var isLoading = false
    @objc dynamic var isBuffering = false
    @objc dynamic var playbackSpeed: Double = 1
    @objc dynamic var timestamp = NSDate()
    @objc dynamic var playbackId: String
    @objc dynamic var options = MetadataOptions()
    @objc dynamic var contextURI = NSURL(string: "spotify:playlist:metadata-qa")!
    init(track: MetadataTrack) { self.track = track; self.playbackId = track.URI.absoluteString! }
}

@objc final class MetadataSmartShuffle: NSObject {
    @objc(shuffleStateWithPlayerState:) dynamic func shuffleState(_ state: NSObject) -> UInt { 0 }
    @objc(shuffleStateWithEntityURL:) dynamic func shuffleState(_ url: NSURL) -> UInt { 0 }
    @objc(checkIsEntitySmartShuffled:) dynamic func isSmartShuffled(_ url: NSURL) -> Bool { false }
}

@objc(SPTNowPlayingPlaybackActionsHandlerImplementation)
final class MetadataPlaybackActions: NSObject {
    @objc dynamic var smartShuffleHandler = MetadataSmartShuffle()
    @objc dynamic func model() -> NSObject { self }
    var commands = [String]()
    @objc dynamic var isPaused = false
    @objc dynamic var isSkippingToNextTrackAllowed = true
    @objc dynamic func playPause() { commands.append("togglePlay") }
    @objc dynamic func skipToPrevious() { commands.append("previous") }
    @objc dynamic func skipToNext() { commands.append("next") }
    @objc dynamic func toggleRepeat() { fatalError("Read-only bridge check issued repeat") }
}

@objc(SPTEsperantoPlayer) final class MetadataPlayer: NSObject {
    @objc dynamic var state: MetadataState
    init(state: MetadataState) { self.state = state }
}

let bridge = SpicyLyricsPlaybackBridge.shared
let track = MetadataTrack(id: "metadata-a", metadata: [
    "title": "Current song", "artist_name": "Current artist", "album_title": "Current album",
    "image_xlarge_url": "spotify:image:0123456789abcdef"
])
let player = MetadataPlayer(state: MetadataState(track: track))
let observer = EeveeSponsorBlockObserver()
observer.esperantoPlayer = player
observer.didChangeState(player.state)
let payload = bridge.sessionPayload()
let presentation = payload?["track"] as? [String: Any] ?? [:]
let pass = presentation["title"] as? String == "Current song"
    && presentation["artist"] as? String == "Current artist"
    && presentation["artwork"] as? String == "https://i.scdn.co/image/0123456789abcdef"
print("\(pass ? "PASS" : "FAIL") metadata follows the authoritative observer even when the legacy player was never captured")
print("title=\(presentation["title"] ?? "nil") artist=\(presentation["artist"] ?? "nil") artwork=\(presentation["artwork"] ?? "nil")")
guard pass else { exit(1) }

track.metadata = ["album_title": "Updated album"]
player.state.timestamp = NSDate()
let partial = bridge.sessionPayload()?["track"] as? [String: Any] ?? [:]
let partialPass = partial["title"] as? String == "Current song"
    && partial["artist"] as? String == "Current artist"
    && partial["album"] as? String == "Updated album"
    && partial["artwork"] as? String == "https://i.scdn.co/image/0123456789abcdef"
print("\(partialPass ? "PASS" : "FAIL") partial metadata updates retain known details only for the current song")
print("title=\(partial["title"] ?? "nil") artist=\(partial["artist"] ?? "nil") album=\(partial["album"] ?? "nil") artwork=\(partial["artwork"] ?? "nil")")
guard partialPass else { exit(1) }

let emptyNext = MetadataTrack(id: "metadata-b", metadata: [:])
player.state = MetadataState(track: emptyNext)
capturedTrackId = "metadata-a"
capturedTrackTitle = "Stale captured song"
capturedArtistName = "Stale captured artist"
let next = bridge.sessionPayload()?["track"] as? [String: Any] ?? [:]
let nextPass = next["id"] as? String == "metadata-b"
    && next["title"] as? String == "Unknown track"
    && next["artist"] as? String == "Unknown artist"
    && next["artwork"] as? String == ""
print("\(nextPass ? "PASS" : "FAIL") a new song never inherits the prior song's cached or captured details")
guard nextPass else { exit(1) }

emptyNext.metadata = ["title": "Next song", "artist_name": "Next artist", "image_url": "https://i.scdn.co/image/next"]
player.state.timestamp = NSDate()
let late = bridge.sessionPayload()?["track"] as? [String: Any] ?? [:]
let latePass = late["title"] as? String == "Next song"
    && late["artist"] as? String == "Next artist"
    && late["artwork"] as? String == "https://i.scdn.co/image/next"
print("\(latePass ? "PASS" : "FAIL") late-arriving current-song metadata replaces the unavailable state")
guard latePass else { exit(1) }

emptyNext.metadata = ["title": "Corrected song title", "artist_name": "Corrected artist", "image_url": "https://i.scdn.co/image/replaced"]
player.state.timestamp = NSDate()
let corrected = bridge.sessionPayload()?["track"] as? [String: Any] ?? [:]
let correctedPass = corrected["title"] as? String == "Corrected song title"
    && corrected["artist"] as? String == "Corrected artist"
    && corrected["artwork"] as? String == "https://i.scdn.co/image/replaced"
print("\(correctedPass ? "PASS" : "FAIL") real current-song corrections replace the cached presentation")
guard correctedPass else { exit(1) }

EeveeSpicyInstallPlaybackControls()
let actions = MetadataPlaybackActions()
_ = actions.model()
player.state.options.shufflingContext = true
player.state.timestamp = NSDate()
let offSnapshot = bridge.sessionPayload() ?? [:]
let coherentOff = offSnapshot["shuffleMode"] as? String == "off"
    && offSnapshot["shuffleEnabled"] as? Bool == false
print("\(coherentOff ? "PASS" : "FAIL") native three-state Off reaches the renderer without stale snapshot reconstruction")
print("mode=\(offSnapshot["shuffleMode"] ?? "nil") enabled=\(offSnapshot["shuffleEnabled"] ?? "nil")")
guard coherentOff else { exit(1) }
let playableID = "3N1zlgIGnFcnNiTuDaeYzy"
emptyNext.URI = NSURL(string: "spotify:track:" + playableID)!
guard bridge.currentDownloadTrackID() == playableID else { exit(1) }
for kind in ["episode", "local", "ad", "show", "album"] {
    emptyNext.URI = NSURL(string: "spotify:\(kind):" + playableID)!
    guard bridge.currentDownloadTrackID() == nil else { exit(1) }
}
print("PASS download identity reads the live player and excludes local songs, ads, podcasts and albums")
guard actions.commands.isEmpty, bridge.miniPlayerState() == nil else { exit(1) }
emptyNext.URI = NSURL(string: "spotify:local:Artist:Album:Song:120")!
observer.didChangeState(player.state)
guard bridge.miniPlayerState()?.paused == false,
      bridge.performMiniCommand("previous"), bridge.performMiniCommand("togglePlay") else { exit(1) }
player.state.isPaused = true
actions.isPaused = true
guard bridge.miniPlayerState()?.paused == true, bridge.performMiniCommand("togglePlay") else { exit(1) }
emptyNext.URI = NSURL(string: "spotify:track:" + playableID)!
guard bridge.performMiniCommand("next") else { exit(1) }
player.state.restrictions.disallowSkippingToPreviousTrack = true
player.state.restrictions.disallowResuming = true
actions.isSkippingToNextTrackAllowed = false
guard bridge.miniPlayerState()?.previous == false, bridge.miniPlayerState()?.toggle == false,
      !bridge.performMiniCommand("previous"), !bridge.performMiniCommand("togglePlay"),
      !bridge.performMiniCommand("next"), !bridge.performMiniCommand("unknown"),
      actions.commands == ["previous", "togglePlay", "togglePlay", "next"] else { exit(1) }
print("PASS mini player sends previous, pause, resume and next once for local and streamed songs, honors player and action restrictions")
