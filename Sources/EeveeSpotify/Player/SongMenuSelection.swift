import UIKit

/// The selection belongs to this sheet, independently of the player and queue.
struct SongMenuSelection: Equatable {
    let id: String
    let title: String

    private static func field(_ value: Any?, _ path: String...) -> Any? {
        var current = value
        for key in path {
            guard let parent = current else { return nil }
            var mirror = Mirror(reflecting: parent)
            if mirror.displayStyle == .optional {
                guard let wrapped = mirror.children.first else { return nil }
                mirror = Mirror(reflecting: wrapped.value)
            }
            current = mirror.children.first(where: { $0.label == key })?.value
        }
        return current
    }

    static func trackID(_ value: Any?) -> String? {
        guard let text = (value as? URL)?.absoluteString ?? value as? String,
              text.utf8.count <= 512 else { return nil }
        var uri = text
        if text.hasPrefix("spotify:context-menu:") {
            let raw = String(text.dropFirst("spotify:context-menu:".count))
            uri = raw.removingPercentEncoding ?? raw
            if uri.hasPrefix("track:") { uri = "spotify:" + uri }
        }
        if uri.hasPrefix("https://open.spotify.com/track/"), let link = URL(string: uri),
           link.pathComponents.count == 3 {
            uri = "spotify:track:" + link.lastPathComponent
        }
        guard uri.hasPrefix("spotify:track:") else { return nil }
        let id = String(uri.dropFirst("spotify:track:".count))
        guard id.utf8.count == 22, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else { return nil }
        return id
    }

    private static func name(_ parameters: Any?) -> String {
        (field(parameters, "header", "header", "title") as? String)
            ?? (field(parameters, "header", "title") as? String) ?? ""
    }

    // The legacy presenter owns a ContextMenu value. Capture it only on
    // presentation, since cells may pre-create and reuse several presenters.
    private static weak var pendingWindow: UIWindow?
    private static var pending: (song: SongMenuSelection, time: CFTimeInterval)?

    static func presenting(_ presenter: AnyObject, in view: UIView?) {
        guard Thread.isMainThread else { return }
        pending = nil
        guard let window = view?.window,
              let menu = field(presenter, "menu"),
              let id = trackID(field(menu, "target", "singleTarget")) else { return }
        let title = name(menu)
        guard !title.isEmpty else { return }
        pendingWindow = window
        pending = (SongMenuSelection(id: id, title: title), CACurrentMediaTime())
    }

    private static func headerMatches(_ view: UIView, title: String) -> Bool {
        if view is UITableView { return false }
        if let label = view as? UILabel, label.text == title { return true }
        return view.subviews.contains { headerMatches($0, title: title) }
    }

    /// A recognized non-song selection is final, even if another controller
    /// in the navigation stack or a related action happens to mention a track.
    enum Resolution {
        case song(SongMenuSelection), excluded, unknown
    }

    private static func fromParameters(_ parameters: Any) -> Resolution {
        guard let target = field(parameters, "selectionContext", "target") else { return .unknown }
        if let type = field(parameters, "pageType"), String(describing: type) != "rootPage" { return .excluded }
        guard let id = trackID(field(target, "singleTarget")) else { return .excluded }
        return .song(SongMenuSelection(id: id, title: name(parameters)))
    }

    static func resolve(_ menu: UIViewController) -> Resolution {
        guard let root = menu.viewIfLoaded else { return .unknown }
        let nav = menu.navigationController
        if let nav, nav.viewControllers.count > 1 { return .excluded }
        let saved = pending
        defer { pending = nil; pendingWindow = nil }

        // Spotify 9.2.2 PageHostingViewController → PageRuntime → PageInstance.
        // Follow named fields only. A Swift struct must never be read as an ObjC ivar.
        var current: UIViewController? = menu
        for _ in 0..<6 {
            guard let owner = current, owner !== nav else { break }
            if let runtime = field(owner, "container", "runtime") {
                let page = field(runtime, "lifetime", "page")
                for source in [field(page, "contentProvider"), field(page, "eventHandler"),
                               field(runtime, "activeDataSource"), page] {
                    if let params = field(source, "parameters") {
                        let result = fromParameters(params)
                        if case .unknown = result { continue }
                        return result
                    }
                }
            }
            current = owner.parent
        }

        let selector = NSSelectorFromString("spt_pageURI")
        for owner in [menu, nav].compactMap({ $0 }) where owner.responds(to: selector) {
            guard let value = owner.perform(selector)?.takeUnretainedValue() else { continue }
            if let id = trackID(value) {
                return .song(SongMenuSelection(id: id, title: saved?.song.id == id ? saved?.song.title ?? "" : ""))
            }
            if let uri = (value as? URL)?.absoluteString ?? value as? String,
               ["album", "playlist", "artist", "show", "episode", "local", "ad"].contains(where: {
                   uri.hasPrefix("spotify:" + $0 + ":")
               }) { return .excluded }
        }
        if let saved, let window = pendingWindow, window.windowScene === root.window?.windowScene,
           CACurrentMediaTime() - saved.time < 1.5, headerMatches(root, title: saved.song.title) {
            return .song(saved.song)
        }

        // Some presentations publish the selection only in the native track
        // action data. Do not inspect arbitrary URLs, related items or closures.
        guard let binder = field(menu, "viewCoordinator", "tableBinder") else { return .unknown }
        var ids = Set<String>()
        for key in ["priorityItems", "listItems"] {
            guard let list = field(binder, key) else { continue }
            for row in Mirror(reflecting: list).children.prefix(64) {
                guard let data = field(row.value, "action", "data") else { continue }
                for key in ["trackUri", "trackURI", "trackURL"] {
                    if let id = trackID(field(data, key)) { ids.insert(id) }
                }
            }
        }
        if ids.count == 1, let id = ids.first { return .song(SongMenuSelection(id: id, title: "")) }
        return ids.isEmpty ? .unknown : .excluded
    }
}
