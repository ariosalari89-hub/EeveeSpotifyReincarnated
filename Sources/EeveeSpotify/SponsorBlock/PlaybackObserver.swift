import Foundation

@objc final class EeveeSponsorBlockObserver: NSObject {
    /// The SPTEsperantoPlayer this observer was registered on (set by
    /// SponsorBlockStateObservableHook before registration). The current
    /// `didChangeState:` callback carries no player argument, but the
    /// skipper needs a player object to seek on — the Esperanto player is
    /// that object on the current path.
    weak var esperantoPlayer: AnyObject?

    /// The confirmed current SPTPlayerObserver callback (same shape the
    /// Karaoke observer uses): SPTEsperantoPlayer calls this, not the
    /// two-argument variants below — those are kept for the legacy
    /// registration path (PlayerServiceObserverHook) on older Spotify.
    @objc func didChangeState(_ newState: AnyObject) {
        guard let player = esperantoPlayer else { return }
        SpicyLyricsPlaybackBridge.shared.processStateChange(player: player, state: newState)
        SponsorBlockSkipper.shared.processStateChange(player: player, state: newState)
    }

    @objc func player(_ player: AnyObject, stateDidChange newState: AnyObject) {
        SpicyLyricsPlaybackBridge.shared.processStateChange(player: player, state: newState)
        SponsorBlockSkipper.shared.processStateChange(player: player, state: newState)
    }

    @objc func player(_ player: AnyObject, stateDidChange newState: AnyObject, fromState oldState: AnyObject) {
        SpicyLyricsPlaybackBridge.shared.processStateChange(player: player, state: newState)
        SponsorBlockSkipper.shared.processStateChange(player: player, state: newState)
    }

    @objc func player(_ player: AnyObject, didEncounterError error: AnyObject) {}
    @objc func player(_ player: AnyObject, didMoveToRelativeTrack relativeIndex: Int) {}
    @objc func player(_ player: AnyObject, queueDidChange queue: AnyObject) {}
}
