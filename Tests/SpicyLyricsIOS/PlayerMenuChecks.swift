import UIKit

// Substitute only the optional companion's action endpoint and the audio engine.
// The actual menu, button, strings, UIKit view lookup and ObjC bridge run here.
@objc(SAPSettingsActions) final class QAMenuActions: NSObject {
    static var calls = [Int]()
    @objc(perform:) class func receive(_ action: Int) { calls.append(action) }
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
    func testPlayerMenu() throws {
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
        more.sendActions(for: .primaryActionTriggered)
        let (nested, _) = present()
        guard SpeedPitchMenu.block(of: nested) == nil else { throw QAFailure(message: "same tap leaked into nested menu") }
        nested.view.removeFromSuperview()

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
    }
}
