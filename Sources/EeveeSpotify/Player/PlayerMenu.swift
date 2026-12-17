import UIKit
import EeveeSpotifyC

enum SpeedPitchMenu {
    // a menu this soon after the ⋯ tap is the player's.
    private static let menuAfterTap: CFTimeInterval = 3

    private static var moreTappedAt: CFTimeInterval = 0
    private static weak var tappedWindow: UIWindow?
    private static var tappedTrack: String?
    private static var watchedKey: UInt8 = 0
    private static var blockKey: UInt8 = 0
    private static var decidedKey: UInt8 = 0
    private static var loggedStructure = false

    private final class TapWatcher: NSObject {
        private weak var touchSender: UIControl?
        private var consumed = false

        func consumeTouch() {
            if touchSender != nil { consumed = true }
        }

        @objc func primary(_ sender: UIControl) {
            // Pair down and activation by control. Rendering the sheet may
            // take longer than our menu discovery timeout on a slow device.
            if touchSender === sender {
                touchSender = nil
                if consumed { return }
            }
            tapped(sender)
        }
        @objc func touch(_ sender: UIControl) {
            touchSender = sender
            consumed = false
            tapped(sender)
        }
        @objc func tapped(_ sender: AnyObject) {
            let view = (sender as? UIGestureRecognizer)?.view ?? (sender as? UIView)
            guard let window = view?.window else { return }
            SpeedPitchMenu.tappedWindow = window
            SpeedPitchMenu.tappedTrack = SpicyLyricsPlaybackBridge.shared.currentDownloadTrackID()
            SpeedPitchMenu.moreTappedAt = CACurrentMediaTime()
        }
        @objc func cancelled() {
            touchSender = nil
            consumed = false
            SpeedPitchMenu.moreTappedAt = 0
            SpeedPitchMenu.tappedTrack = nil
            SpeedPitchMenu.tappedWindow = nil
        }
    }

    private static let watcher = TapWatcher()

    // The redesigned header can move the same action into the navigation bar.
    // Resolve only the player's named menu views, never the window's other ⋯ buttons.
    static func watchMoreButton(in header: UIViewController) {
        func field(_ owner: AnyObject, _ name: String) -> AnyObject? {
            guard let cls = object_getClass(owner),
                  let ivar = class_getInstanceVariable(cls, name) else { return nil }
            return object_getIvar(owner, ivar) as AnyObject?
        }
        if let items = field(header, "hostBarItems"),
           let view = field(items, "contextMenuView") as? UIView { watch(view) }
        if let button = header.viewIfLoaded?.eeveeFirst(UIView.self, where: {
            $0.accessibilityIdentifier == "Context menu"
        }) {
            watch(button)
        } else if let view = field(header, "$__lazy_storage_$_contextMenuButtonView") as? UIView {
            watch(view)
        }
    }

    private static func watch(_ view: UIView) {
        let button = (view.eeveeFirst(UIControl.self) as UIView?) ?? view
        guard objc_getAssociatedObject(button, &watchedKey) == nil else { return }
        objc_setAssociatedObject(button, &watchedKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // a control is watched through its own touch down: a recognizer on it took part in its touches, and a
        // touch up can come after the ⋯ card already used the tap.
        if let control = button as? UIControl {
            control.addTarget(watcher, action: #selector(TapWatcher.touch(_:)), for: .touchDown)
            control.addTarget(watcher, action: #selector(TapWatcher.primary(_:)), for: .primaryActionTriggered)
            control.addTarget(watcher, action: #selector(TapWatcher.cancelled), for: [.touchCancel, .touchUpOutside])
        } else {
            let tap = UITapGestureRecognizer(target: watcher, action: #selector(TapWatcher.tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesEnded = false
            button.addGestureRecognizer(tap)
        }
    }

    static func block(of menu: UIViewController) -> SpeedPitchMenuView? {
        objc_getAssociatedObject(menu, &blockKey) as? SpeedPitchMenuView
    }

    // decided once per menu; the tap is used up, so a sheet that menu opens in turn isn't taken for it.
    private static func isPlayerMenu(_ menu: UIViewController) -> Bool {
        if let decided = objc_getAssociatedObject(menu, &decidedKey) as? Bool { return decided }
        let ours = tappedWindow != nil && moreTappedAt > 0 && CACurrentMediaTime() - moreTappedAt < menuAfterTap
            && tappedWindow?.windowScene === menu.viewIfLoaded?.window?.windowScene
        if ours {
            watcher.consumeTouch()
            moreTappedAt = 0
            tappedWindow = nil
            if let tappedTrack, EeveePixieSongActionAvailable() {
                objc_setAssociatedObject(menu, &songKey, tappedTrack, .OBJC_ASSOCIATION_COPY_NONATOMIC)
            }
            tappedTrack = nil
        }
        objc_setAssociatedObject(menu, &decidedKey, ours, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return ours
    }

    private static var songKey: UInt8 = 0

    static func install(in menu: UIViewController) {
        guard let root = menu.viewIfLoaded, root.window != nil,
              let table = root.eeveeFirst(UITableView.self) else { return }
        let width = table.bounds.width
        guard width > 0 else { return }

        guard let block = block(of: menu) else {
            let player = isPlayerMenu(menu)
            let selection = SongMenuSelection.resolve(menu)
            var song: SongMenuSelection?
            switch selection {
            case .excluded: return
            case .song(let item): if EeveePixieSelectedSongAvailable() { song = item }
            case .unknown: break
            }
            guard player || song != nil else { return }
            _ = copyRowFont(from: table)
            let headerFree = (table.tableHeaderView?.bounds.height ?? 0) < 1
            if !loggedStructure {
                loggedStructure = true
                eeveeLog("[EeveeSpotify][SpeedPitch] menu table %@, header %@, footer %@", NSStringFromClass(type(of: table)),
                         table.tableHeaderView.map { NSStringFromClass(type(of: $0)) } ?? "none",
                         table.tableFooterView.map { NSStringFromClass(type(of: $0)) } ?? "none")
            }
            let block = SpeedPitchMenuView(frame: .zero)
            block.showsPlaybackControls = player
            if let song {
                block.addSongDownload(for: song.id, selectedTitle: song.title)
            } else if case .unknown = selection, let id = objc_getAssociatedObject(menu, &songKey) as? String {
                block.addSongDownload(for: id)
            }
            block.frame = CGRect(x: 0, y: 0, width: width, height: block.menuHeight)
            block.table = table
            block.inFooter = player && !headerFree && (table.tableFooterView?.bounds.height ?? 0) < 1
            objc_setAssociatedObject(menu, &blockKey, block, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            place(block, in: table)
            return
        }

        // put it back when Spotify replaced the view, or at the table's new width.
        let fontChanged = copyRowFont(from: table)
        let placed = block.inFooter ? table.tableFooterView : table.tableHeaderView
        if fontChanged { block.fontChanged() }
        let attached = placed === block || (placed is SongHeader && placed === block.superview)
        if !attached || abs(block.frame.width - width) > 0.5 || fontChanged {
            block.frame = CGRect(x: 0, y: block.frame.minY, width: width, height: block.menuHeight)
            place(block, in: table)
        }
    }

    // the font and title x most of Spotify's rows share (not a track header's), which already follow the iOS text
    // size. whether either changed.
    private static func copyRowFont(from table: UITableView) -> Bool {
        let titles = table.visibleCells.compactMap { $0.eeveeFirst(UILabel.self, where: { !($0.text ?? "").isEmpty }) }
        let fonts = Dictionary(grouping: titles, by: \.font)
        guard let most = fonts.max(by: { $0.value.count < $1.value.count }), let font = most.key else { return false }
        let x = most.value[0].convert(CGPoint.zero, to: table).x.rounded()
        guard font != SpeedPitchMenuView.rowFont || x != SpeedPitchMenuView.titleX else { return false }
        SpeedPitchMenuView.rowFont = font
        SpeedPitchMenuView.titleX = x
        return true
    }

    private static func place(_ block: SpeedPitchMenuView, in table: UITableView) {
        block.table = table
        if block.inFooter {
            table.tableFooterView = block
        } else if let original = table.tableHeaderView, original !== block, original.bounds.height >= 1 {
            // Keep Spotify's track header attached above Download, even when
            // its footer is already occupied. Reuse our host on relayout.
            let host: SongHeader
            if let existing = original as? SongHeader {
                host = existing
            } else {
                table.tableHeaderView = nil
                host = SongHeader(frame: original.frame)
                host.addSubview(original)
                host.addSubview(block)
            }
            host.sizeForMenu(block)
            table.tableHeaderView = host
        } else {
            table.tableHeaderView = block
        }
        table.invalidateIntrinsicContentSize()
    }
}

final class SongHeader: UIView {
    func sizeForMenu(_ block: SpeedPitchMenuView) {
        guard let original = subviews.first, original !== block else { return }
        original.frame = CGRect(origin: .zero, size: CGSize(width: block.bounds.width, height: original.bounds.height))
        block.frame.origin = CGPoint(x: 0, y: original.bounds.maxY)
        frame.size = CGSize(width: block.bounds.width, height: block.frame.maxY)
    }
}
