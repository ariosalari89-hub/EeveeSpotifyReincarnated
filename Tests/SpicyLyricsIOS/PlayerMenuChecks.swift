import UIKit

// Substitute only the optional companion's action endpoint and the audio engine.
// The actual menu, button, strings, UIKit view lookup and ObjC bridge run here.
@objc(SAPSettingsActions) final class QAMenuActions: NSObject {
    static var calls = [Int]()
    static var selected = [String]()
    @objc(downloadSongWithURI:title:) class func receive(_ uri: NSString, title: NSString) {
        selected.append((uri as String) + "|" + (title as String))
    }
    @objc(perform:) class func receive(_ action: Int) { calls.append(action) }
}

private enum QATarget { case singleTarget(URL), multiTarget([URL]) }
private struct QASelection { let target: QATarget }
private struct QAHeading { let title: String }
private enum QAHeaderStyle { case header(QAHeading) }
private enum QAPageType { case rootPage, subPage }
private struct QAParameters { let pageType: QAPageType; let selectionContext: QASelection; let header: QAHeaderStyle }
private struct QAProvider { let parameters: QAParameters }
private struct QAPage { let contentProvider: QAProvider }
private struct QALifetime { let page: QAPage }
private struct QARuntime { let lifetime: QALifetime }
private struct QAHost { let runtime: QARuntime }
private final class QASheet: UIViewController {
    var container: QAHost?
    var uri: NSURL?
    @objc func spt_pageURI() -> NSURL? { uri }
}
private struct QAMenuModel { let target: QATarget; let header: QAHeaderStyle }
private final class QAPresenter: NSObject {
    let menu: QAMenuModel
    init(menu: QAMenuModel) { self.menu = menu }
}

enum SpeedPitch {
    static let speedRange = 0.5...2.0, pitchRange = -12.0...12.0
    static let typedSpeedRange = 0.25...4.0, typedPitchRange = -24.0...24.0
    static let speedAvailable = true, pitchAvailable = true
    static var speed = 1.0, semitones = 0.0
    static func applyPitchFollowsSpeed(_ value: Bool) {}
    static func snapped(_ value: Double) -> Double { value }
}
struct QASpeedOptions { var pitchFollowsSpeed = true }
extension UserDefaults { static var speedPitchOptions = QASpeedOptions() }
final class GradientView: UIView {}
struct WindowHelper {
    static let shared = WindowHelper()
    var rootViewController: UIViewController { fatalError("unexpected value prompt") }
}
func eeveeLog(_ format: String, _ arguments: CVarArg...) {}
extension String {
    var localized: String { NSLocalizedString(self, comment: "") }
    var uiKitLocalized: String { self }
    func localizeWithFormat(_ values: CVarArg...) -> String { String(format: localized, arguments: values) }
}

extension QARunner {
    func testPlayerMenu() async throws {
        let header = UIViewController()
        header.view.frame = source.view.bounds
        source.view.addSubview(header.view)
        let more = UIButton(frame: CGRect(x: 16, y: 44, width: 44, height: 44))
        more.accessibilityIdentifier = "Context menu"
        header.view.addSubview(more)
        let bridge = SpicyLyricsPlaybackBridge.shared
        defer { header.view.removeFromSuperview(); bridge.downloadID = nil }
        SpeedPitchMenu.watchMoreButton(in: header)
        SpeedPitchMenu.watchMoreButton(in: header)
        let song = "0123456789abcdefghijkl"
        bridge.downloadID = song
        QAMenuActions.calls.removeAll()

        func present(hasHeader: Bool = false) -> (UIViewController, UITableView) {
            let menu = UIViewController()
            menu.view.frame = header.view.bounds
            header.view.addSubview(menu.view)
            SpeedPitchMenu.install(in: menu) // first layout before Spotify added its table
            let table = UITableView(frame: menu.view.bounds, style: .plain)
            table.backgroundColor = UIColor(white: 0.12, alpha: 1)
            if hasHeader { table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 60)) }
            menu.view.addSubview(table)
            SpeedPitchMenu.install(in: menu)
            SpeedPitchMenu.install(in: menu)
            table.layoutIfNeeded()
            return (menu, table)
        }
        func download(_ view: UIView) -> UIControl? {
            view.eeveeFirst(UIControl.self, where: { $0.accessibilityIdentifier == "eevee-now-playing-download" })
        }
        more.sendActions(for: .touchDown)
        more.sendActions(for: .touchCancel)
        let (unrelated, _) = present()
        guard SpeedPitchMenu.block(of: unrelated) == nil else { throw QAFailure(message: "cancelled tap leaked into a different menu") }
        unrelated.view.removeFromSuperview()

        more.sendActions(for: .touchDown)
        let (menu, table) = present()
        guard let block = table.tableHeaderView as? SpeedPitchMenuView,
              block === SpeedPitchMenu.block(of: menu),
              let button = download(block), button.window != nil, button.bounds.height >= 44,
              button.accessibilityLabel == "Download song",
              let speed = block.eeveeFirst(UIControl.self, where: { $0.accessibilityLabel == "Speed & pitch" }),
              speed.frame.minY >= button.frame.maxY, speed.frame.maxY <= block.bounds.height + 0.5
        else { throw QAFailure(message: "Now Playing download and speed rows missing, duplicated or overlapping") }
        let capture = UIGraphicsImageRenderer(bounds: block.bounds).pngData { context in
            table.backgroundColor?.setFill()
            context.fill(block.bounds)
            block.layer.render(in: context.cgContext)
        }
        try capture.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qa-player-menu.png"))
        button.sendActions(for: .touchUpInside)
        button.sendActions(for: .touchUpInside)
        guard QAMenuActions.calls == [0] else { throw QAFailure(message: "download must forward one settings action") }
        menu.view.removeFromSuperview()
        // Simulate a stalled first presentation beyond the menu discovery
        // timeout. Its delayed up event must not arm the next sheet.
        try await Task.sleep(nanoseconds: 3_100_000_000)
        more.sendActions(for: .primaryActionTriggered)
        let (nested, _) = present()
        guard SpeedPitchMenu.block(of: nested) == nil else { throw QAFailure(message: "same tap leaked into nested menu") }
        nested.view.removeFromSuperview()

        more.sendActions(for: .primaryActionTriggered)
        let (keyboard, _) = present()
        guard let accessible = SpeedPitchMenu.block(of: keyboard), download(accessible) != nil else {
            throw QAFailure(message: "standalone activation after a paired touch was dropped")
        }
        keyboard.view.removeFromSuperview()
        checks.append("Delayed touch-up cannot reopen player controls in the next sheet. A subsequent keyboard action still opens them.")

        more.sendActions(for: .touchDown)
        let (stale, other) = present(hasHeader: true)
        bridge.downloadID = "1234567890abcdefghijkl"
        guard let footer = other.tableFooterView, let oldButton = download(footer),
              other.tableHeaderView?.bounds.height == 60 else { throw QAFailure(message: "native menu header lost") }
        oldButton.sendActions(for: .touchUpInside)
        guard !oldButton.isEnabled, QAMenuActions.calls == [0] else { throw QAFailure(message: "download started after a track change") }
        stale.view.removeFromSuperview()

        bridge.downloadID = nil
        more.sendActions(for: .touchDown)
        let (local, _) = present()
        guard let localBlock = SpeedPitchMenu.block(of: local), download(localBlock) == nil,
              localBlock.bounds.height < block.bounds.height else { throw QAFailure(message: "download shown for ineligible media") }
        local.view.removeFromSuperview()
        checks.append("Now Playing menu passed: one Settings download, speed row retained, header/footer, cancellation, nested menu, ineligible media and song change")

        let selected = "spotify:track:1234567890abcdefghijkl"
        let link = URL(string: selected)!
        let title = "Song selected on Home"
        let heading = QAHeaderStyle.header(QAHeading(title: title))
        func sheet(_ target: QATarget?, type: QAPageType = .rootPage, page: String? = nil) -> (QASheet, UITableView) {
            let menu = QASheet()
            if let target {
                let params = QAParameters(pageType: type, selectionContext: QASelection(target: target), header: heading)
                let lifetime = QALifetime(page: QAPage(contentProvider: QAProvider(parameters: params)))
                menu.container = QAHost(runtime: QARuntime(lifetime: lifetime))
            }
            menu.uri = page.flatMap { NSURL(string: $0) }
            menu.view.frame = header.view.bounds
            let label = UILabel(frame: CGRect(x: 16, y: 0, width: 310, height: 56))
            label.text = title
            menu.view.addSubview(label)
            let table = UITableView(frame: CGRect(x: 0, y: 56, width: 330, height: 280))
            table.backgroundColor = UIColor(white: 0.12, alpha: 1)
            let native = UILabel(frame: CGRect(x: 0, y: 0, width: 330, height: 60))
            native.textColor = .white
            native.text = "    " + title
            native.accessibilityIdentifier = "native-header"
            table.tableHeaderView = native
            table.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 330, height: 46))
            menu.view.addSubview(table)
            header.view.addSubview(menu.view)
            for _ in 0..<3 { SpeedPitchMenu.install(in: menu); table.layoutIfNeeded() }
            return (menu, table)
        }
        bridge.downloadID = song
        let (home, listing) = sheet(.singleTarget(link))
        guard let homeBlock = SpeedPitchMenu.block(of: home), !homeBlock.showsPlaybackControls,
              let row = download(homeBlock), let host = listing.tableHeaderView,
              host.subviews.first?.accessibilityIdentifier == "native-header", host.subviews.count == 2,
              homeBlock.frame.minY == 60, row.frame.height >= 44, listing.tableFooterView?.bounds.height == 46,
              host.bounds.height == 60 + row.bounds.height else {
            throw QAFailure(message: "Home needs a single download action below its existing header, without playback settings")
        }
        let homeImage = UIGraphicsImageRenderer(bounds: host.bounds).pngData { context in
            listing.backgroundColor?.setFill()
            context.fill(host.bounds)
            host.layer.render(in: context.cgContext)
        }
        try homeImage.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qa-track-menu.png"))
        row.sendActions(for: .touchUpInside)
        row.sendActions(for: .touchUpInside)
        guard QAMenuActions.selected == [selected + "|" + title], QAMenuActions.calls == [0],
              bridge.downloadID == song else { throw QAFailure(message: "Home selected the wrong song or changed playback") }
        home.view.removeFromSuperview()
        bridge.downloadID = nil
        let (library, _) = sheet(nil, page: "spotify:context-menu:" + selected)
        guard let item = SpeedPitchMenu.block(of: library), let libraryButton = download(item) else {
            throw QAFailure(message: "track menu missing with playback stopped")
        }
        libraryButton.sendActions(for: .touchUpInside)
        guard QAMenuActions.selected == [selected + "|" + title, selected + "|"] else {
            throw QAFailure(message: "menu URI selection not forwarded")
        }
        library.view.removeFromSuperview()
        let presenter = QAPresenter(menu: QAMenuModel(target: .singleTarget(link), header: heading))
        SongMenuSelection.presenting(presenter, in: more)
        let (legacy, _) = sheet(nil)
        guard SpeedPitchMenu.block(of: legacy) != nil else { throw QAFailure(message: "missing legacy presenter song") }
        legacy.view.removeFromSuperview()
        for (other, _) in [sheet(nil), sheet(.multiTarget([link])), sheet(.singleTarget(link), type: .subPage),
                           sheet(.singleTarget(URL(string: "spotify:album:1234567890abcdefghijkl")!)),
                           sheet(nil, page: "spotify:track:short"), sheet(nil, page: "spotify:episode:1234567890abcdefghijkl")] {
            guard SpeedPitchMenu.block(of: other) == nil else { throw QAFailure(message: "unrelated menu inherited a song") }
            other.view.removeFromSuperview()
        }
        checks.append("Home downloads the selected song exactly once while another plays. Stopped playback, native header and footer, legacy presentation, nested pages, album, episode, malformed and multi-target menus passed.")
    }
}
