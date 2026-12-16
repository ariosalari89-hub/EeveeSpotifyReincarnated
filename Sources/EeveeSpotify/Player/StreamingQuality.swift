import Foundation
import ObjectiveC.runtime

/// Apply this release's requested defaults once, using Spotify's own settings
/// setters. Read both preferences back before marking the migration complete.
final class StreamingQuality {
    static let shared = StreamingQuality(defaults: .standard)
    private let defaults: UserDefaults
    private static let appliedKey = "eevee.streamingQuality.wifiAndCellular.v1"
    private weak var preferences: NSObject?
    private var selection: Int?
    private var applying = false
    private var attempts = 0
    private var finished: Bool

    init(defaults: UserDefaults) {
        self.defaults = defaults
        finished = defaults.bool(forKey: Self.appliedKey)
    }

    // Both inputs may arrive on Spotify worker queues in either order.
    // Dispatch outside the original getter to avoid re-entering it mid-read.
    static func received(preferences: NSObject) {
        // Our own validation reads pass through the same Spotify getters.
        if Thread.isMainThread && (shared.applying || shared.finished) { return }
        DispatchQueue.main.async { [weak preferences] in
            if let preferences { shared.observe(preferences: preferences) }
        }
    }

    static func received(product: NSDictionary) {
        let value = product["audio-quality"] ?? product["very-high-bitrate"]
        guard let value = value as? String ?? (value as? NSNumber)?.stringValue else { return }
        DispatchQueue.main.async { shared.observe(product: ["audio-quality": value]) }
    }

    func observe(product: NSDictionary) {
        guard !finished, !applying else { return }
        let value = product["audio-quality"]
        // In 9.2.2 account quality 0 offers through High. Both 1 and 2
        // offer Very High. These are distinct from the actual preference enum.
        switch value as? String ?? (value as? NSNumber)?.stringValue {
        case "0": selection = 3
        case "1", "2": selection = 4
        default: return
        }
        applyIfReady()
    }

    func observe(preferences: NSObject) {
        guard !finished, !applying else { return }
        self.preferences = preferences
        applyIfReady()
    }

    private func applyIfReady() {
        guard attempts < 3, let prefs = preferences, let selection,
              let wifi = Setting(prefs, "audioPlayBitrateNonMetered", "setAudioPlayBitrateNonMetered:"),
              let cellular = Setting(prefs, "audioPlayBitrate", "setAudioPlayBitrate:") else { return }
        attempts += 1
        applying = true
        defer { applying = false }
        if wifi.read() != selection { wifi.write(selection) }
        if cellular.read() != selection { cellular.write(selection) }
        guard wifi.read() == selection, cellular.read() == selection else { return }
        finished = true
        defaults.set(true, forKey: Self.appliedKey)
        NSLog("[EeveeSpotify][Streaming] Wi-Fi and cellular preferences confirmed: %@", selection == 4 ? "Very High" : "High")
    }

    private struct Setting {
        let read: () -> Int
        let write: (Int) -> Void
        init?(_ prefs: NSObject, _ name: String, _ setterName: String) {
            let get = NSSelectorFromString(name), set = NSSelectorFromString(setterName)
            guard let cls = object_getClass(prefs),
                  let getter = class_getInstanceMethod(cls, get),
                  let setter = class_getInstanceMethod(cls, set),
                  let getType = method_getTypeEncoding(getter),
                  let setType = method_getTypeEncoding(setter),
                  String(cString: getType) == "q16@0:8",
                  String(cString: setType) == "v24@0:8q16" else { return nil }
            typealias Get = @convention(c) (AnyObject, Selector) -> Int
            typealias SetValue = @convention(c) (AnyObject, Selector, Int) -> Void
            let readIMP = unsafeBitCast(method_getImplementation(getter), to: Get.self)
            let writeIMP = unsafeBitCast(method_getImplementation(setter), to: SetValue.self)
            read = { readIMP(prefs, get) }
            write = { writeIMP(prefs, set, $0) }
        }
    }
}
