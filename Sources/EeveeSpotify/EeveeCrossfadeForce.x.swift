import Foundation
import Orion

// The fade engine reads crossfade-enable from the persisted prefs; the duration
// slider writes setAudioCrossfadeTime: but never flips audioCrossfade, so it
// stays disabled (gapless). Keep the enable bool in sync with the duration.

struct EeveeCrossfadePrefGroup: HookGroup {}

class PreferencesCrossfadeHook: ClassHook<NSObject> {
    typealias Group = EeveeCrossfadePrefGroup
    static let targetName = "_TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation"

    func audioPlayBitrate() -> Int {
        let result = orig.audioPlayBitrate()
        StreamingQuality.received(preferences: target)
        return result
    }

    func audioPlayBitrateNonMetered() -> Int {
        let result = orig.audioPlayBitrateNonMetered()
        StreamingQuality.received(preferences: target)
        return result
    }

    func setAudioCrossfadeTime(_ value: Int) {
        orig.setAudioCrossfadeTime(value)
        orig.setAudioCrossfade(value > 0)
    }

    // Passthrough; declared so orig.setAudioCrossfade is callable above.
    func setAudioCrossfade(_ value: Bool) {
        orig.setAudioCrossfade(value)
    }
}

enum EeveeCrossfade {
    // forced in 9.2's remote configuration (rewriteRemoteConfigurationData), where a Spotify experiment now
    // turns crossfade off: the settings row, the core's own gate, and both sides reading crossfade from the
    // local prefs the hook above keeps in step, rather than the server's playback settings.
    static let replacements = [
        EeveePropertyReplacement(name: "crossfade_enabled", scope: "ios-feature-settings", modification: .forceBool(true)),
        EeveePropertyReplacement(name: "crossfade_enabled", scope: "core-playback-setup", modification: .forceBool(true)),
        EeveePropertyReplacement(name: "use_playback_settings_crossfade", scope: "ios-feature-settings", modification: .forceBool(false)),
        EeveePropertyReplacement(name: "use_playback_settings_crossfade", scope: "playback-settings", modification: .forceBool(false)),
    ]
}

func activateEeveeCrossfadeForce() {
    guard NSClassFromString(PreferencesCrossfadeHook.targetName) != nil else {
        eeveeLog("[EeveeSpotify][Crossfade] Skipped: \(PreferencesCrossfadeHook.targetName) not found")
        return
    }
    EeveeCrossfadePrefGroup().activate()
    if let cls = NSClassFromString(StreamingPreferencesServiceHook.targetName),
       class_getInstanceMethod(cls, NSSelectorFromString("preferences")) != nil,
       class_getInstanceMethod(cls, NSSelectorFromString("corePreferences")) != nil {
        StreamingPreferencesServiceGroup().activate()
    }
}

struct StreamingPreferencesServiceGroup: HookGroup {}

// Capture the existing preferences instance during normal playback setup,
// even before the user opens Media Quality.
class StreamingPreferencesServiceHook: ClassHook<NSObject> {
    typealias Group = StreamingPreferencesServiceGroup
    static let targetName = "_TtC31Preferences_CorePreferencesImpl26CorePreferencesServiceImpl"

    func preferences() -> NSObject {
        let preferences = orig.preferences()
        StreamingQuality.received(preferences: preferences)
        return preferences
    }

    func corePreferences() -> NSObject {
        let preferences = orig.corePreferences()
        StreamingQuality.received(preferences: preferences)
        return preferences
    }
}
