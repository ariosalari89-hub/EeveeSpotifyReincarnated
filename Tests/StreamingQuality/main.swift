import Foundation

final class Preferences: NSObject {
    var wifi = 0, mobile = 2, writes = 0, downloads = 2
    var allowMobileWrite = true
    @objc func audioPlayBitrateNonMetered() -> Int { wifi }
    @objc func audioPlayBitrate() -> Int { mobile }
    @objc func setAudioPlayBitrateNonMetered(_ value: Int) { wifi = value; writes += 1 }
    @objc func setAudioPlayBitrate(_ value: Int) { if allowMobileWrite { mobile = value }; writes += 1 }
    @objc func setAudioSyncBitrate(_ value: Int) { downloads = value }
}
final class WrongABI: NSObject {
    @objc func audioPlayBitrateNonMetered() -> Int { 0 }
    @objc func audioPlayBitrate() -> Int { 0 }
    @objc func setAudioPlayBitrateNonMetered(_ value: Int) { fatalError("partial write") }
    @objc func setAudioPlayBitrate(_ value: Bool) { fatalError("bad ABI") }
}

let suite = "StreamingQuality-\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }

for (product, expected) in [("1", 4), ("2", 4), ("0", 3)] {
    defaults.removePersistentDomain(forName: suite)
    let prefs = Preferences()
    let changer = StreamingQuality(defaults: defaults)
    changer.observe(preferences: prefs)
    changer.observe(product: ["audio-quality": "invalid"])
    precondition(prefs.writes == 0)
    changer.observe(product: ["audio-quality": product])
    precondition(prefs.wifi == expected && prefs.mobile == expected && prefs.downloads == 2)
    prefs.mobile = 1
    let relaunched = StreamingQuality(defaults: defaults)
    relaunched.observe(product: ["audio-quality": product])
    relaunched.observe(preferences: prefs)
    precondition(prefs.mobile == 1 && prefs.writes == 2)
}
print("PASS two native streaming preferences follow account limits and preserve downloads and later choices")

defaults.removePersistentDomain(forName: suite)
let quality = StreamingQuality(defaults: defaults)
let invalid = WrongABI()
quality.observe(product: ["audio-quality": 1])
quality.observe(preferences: invalid)
let current = Preferences()
current.allowMobileWrite = false
quality.observe(preferences: current)
precondition(current.wifi == 4 && current.mobile == 2)
current.allowMobileWrite = true
quality.observe(preferences: current)
precondition(current.wifi == 4 && current.mobile == 4 && current.writes == 3)
print("PASS mismatched setters are declined and an unconfirmed write can retry")
