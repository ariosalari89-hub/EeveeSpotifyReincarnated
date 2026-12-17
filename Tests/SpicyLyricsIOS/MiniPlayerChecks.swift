import UIKit

// Supply the host preferences and measured tab inset to the production card.
enum GlassTabBar { static var extraHeight: CGFloat = 0 }
struct PerfMeter { init(_ name: String) {} }
struct NowPlayingBarOptions: Equatable {
    var albumTint = true
    var roundArtwork = false
}
extension UserDefaults { static var nowPlayingBarOptions = NowPlayingBarOptions() }
extension Notification.Name {
    static let eeveeNowPlayingBarOptionsChanged = Notification.Name("EeveeNowPlayingBarOptionsChanged")
}

extension QARunner {
    // Compare the actual opaque spans, including the pause gap. Matching the
    // image canvas alone would miss heavier symbols inside the same button.
    private func checkMiniIcon(_ button: UIButton, _ spans: [Range<Int>], height: Int) throws {
        guard let icon = button.image(for: .normal), icon.size == CGSize(width: 24, height: 24),
              icon.renderingMode == .alwaysTemplate, !icon.isSymbolImage, let cg = icon.cgImage else {
            throw QAFailure(message: "mini icon needs a 24pt template without symbol padding")
        }
        var pixels = [UInt8](repeating: 0, count: 72 * 72 * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 72, height: 72,
                                          bitsPerComponent: 8, bytesPerRow: 72 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw QAFailure(message: "mini icon alpha capture")
            }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: 72, height: 72))
        }
        func painted(_ x: Int, _ y: Int) -> Bool { pixels[(y * 72 + x) * 4 + 3] >= 128 }
        let center = (0..<72).filter { painted($0, 36) }
        let expected = spans.flatMap { Array($0) }
        let rows = (0..<72).filter { y in (0..<72).contains { painted($0, y) } }
        guard Set(center).symmetricDifference(expected).count <= 2,
              abs(rows.count - height) <= 2,
              abs((rows.first ?? 0) + (rows.last ?? 0) - 71) <= 1 else {
            throw QAFailure(message: "mini icon proportions or alignment changed for \(button.accessibilityLabel ?? "")")
        }
    }

    func testMiniPlayer() throws {
        let bridge = SpicyLyricsPlaybackBridge.shared
        let controller = UIViewController()
        let bar = controller.view!
        let container = UIViewController()
        let host = container.view!
        host.frame = CGRect(x: 0, y: 74, width: 350, height: 88)
        source.view.addSubview(host)
        bar.frame = CGRect(x: 0, y: 16, width: 350, height: 56)
        host.addSubview(bar)
        defer { host.removeFromSuperview(); bridge.miniState = nil; GlassTabBar.extraHeight = 0 }
        bar.layer.cornerRadius = 28
        bar.clipsToBounds = true
        bar.backgroundColor = UIColor(red: 0.13, green: 0.19, blue: 0.17, alpha: 1)
        let art = UIImageView(frame: CGRect(x: 10, y: 7, width: 42, height: 42))
        art.image = UIImage(systemName: "music.note")
        art.contentMode = .center
        art.backgroundColor = .systemIndigo
        art.tintColor = .white
        bar.addSubview(art)
        let title = UILabel(frame: CGRect(x: 60, y: 0, width: 135, height: 54))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .white
        title.text = "Local audio"
        bar.addSubview(title)
        let progress = UIView(frame: CGRect(x: 16, y: 53, width: 202, height: 3))
        progress.backgroundColor = .white
        bar.addSubview(progress)
        let controls = UIStackView()
        controls.axis = .horizontal
        controls.distribution = .fillEqually
        controls.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            controls.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -9),
            controls.heightAnchor.constraint(equalToConstant: 44),
            controls.widthAnchor.constraint(equalToConstant: 132)
        ])
        let native = UIButton(type: .system)
        native.accessibilityIdentifier = "now-playing-bar-play-button"
        controls.addArrangedSubview(UIButton())
        controls.addArrangedSubview(native)
        bar.layoutIfNeeded()
        bridge.miniState = (false, true, true, true)
        MiniPlayerTransport.install(in: controller)
        controls.insertArrangedSubview(UIButton(), at: 1)
        MiniPlayerTransport.install(in: controller)
        bar.layoutIfNeeded()
        guard let row = bar.subviews.compactMap({ $0 as? MiniPlayerTransport }).first,
              row === MiniPlayerTransport.attach(to: controls), row.arrangedSubviews.count == 3,
              bar.subviews.compactMap({ $0 as? MiniPlayerTransport }).count == 1,
              controls.alpha == 0, controls.accessibilityElementsHidden, !controls.isUserInteractionEnabled,
              title.frame.maxX <= row.frame.minX, row.frame.maxY <= progress.frame.minY,
              bar.bounds.contains(row.frame) else { throw QAFailure(message: "mini controls duplicated, clipped or overlapped") }
        let buttons = row.arrangedSubviews.compactMap { $0 as? UIButton }
        guard buttons.map({ $0.accessibilityLabel ?? "" }) == ["Previous track", "Pause", "Next track"],
              buttons.allSatisfy({ $0.bounds.width >= 43.9 && $0.bounds.height >= 43.9 && $0.image(for: .normal) != nil }) else {
            throw QAFailure(message: "previous/pause/next mini-player buttons missing or too small")
        }
        try checkMiniIcon(buttons[0], [12..<60], height: 54)
        try checkMiniIcon(buttons[1], [15..<27, 45..<57], height: 54)
        try checkMiniIcon(buttons[2], [12..<60], height: 54)
        let capture = UIGraphicsImageRenderer(bounds: bar.bounds).pngData { context in
            bar.layer.render(in: context.cgContext)
        }
        try capture.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qa-mini-player.png"))
        for button in buttons {
            let point = button.convert(CGPoint(x: 22, y: 22), to: bar)
            guard bar.hitTest(point, with: nil) === button else { throw QAFailure(message: "mini button hit test") }
            button.sendActions(for: .touchUpInside)
        }
        guard buttons[1].accessibilityLabel == "Play", bridge.miniCommands == ["previous","togglePlay","next"]
        else { throw QAFailure(message: "wrong mini-player action or paused icon") }
        try checkMiniIcon(buttons[1], [18..<63], height: 51)
        let paused = UIGraphicsImageRenderer(bounds: bar.bounds).pngData { context in
            bar.layer.render(in: context.cgContext)
        }
        try paused.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qa-mini-player-play.png"))
        checks.append("Mini icon geometry passed 24pt templates, centered 18pt skips, two 4pt pause bars, 6pt gap and optically offset play")
        if #available(iOS 26.0, *) {
            GlassTabBar.extraHeight = 4
            GlassNowPlayingBar.style(container)
            bar.backgroundColor = .systemTeal
            MiniPlayerTransport.install(in: controller)
            bar.clipsToBounds = false
            art.clipsToBounds = false
            GlassNowPlayingBar.style(container)
            host.layoutIfNeeded()
            guard let glass = host.subviews.first as? UIVisualEffectView, glass.effect is UIGlassEffect,
                  !glass.isUserInteractionEnabled, glass.frame == bar.convert(bar.bounds, to: host),
                  glass.frame.minY == 12, bar.clipsToBounds, art.clipsToBounds,
                  bar.layer.cornerRadius == 28, progress.superview === bar, row.frame.maxY <= progress.frame.minY,
                  host.subviews.filter({ $0 is UIVisualEffectView }).count == 1,
                  bar.subviews.filter({ $0 is MiniPlayerTransport }).count == 1
            else { throw QAFailure(message: "glass pane, card, artwork or controls lost on relayout") }
            for button in buttons {
                let point = button.convert(CGPoint(x: 22, y: 22), to: host)
                guard host.hitTest(point, with: nil) === button else { throw QAFailure(message: "glass intercepted mini button") }
                button.sendActions(for: .touchUpInside)
            }
            guard bridge.miniCommands == ["previous","togglePlay","next","previous","togglePlay","next"],
                  buttons[1].accessibilityLabel == "Pause" else { throw QAFailure(message: "wrong glass transport action") }
            try checkMiniIcon(buttons[1], [15..<27, 45..<57], height: 54)
            let image = UIGraphicsImageRenderer(bounds: host.bounds).pngData { _ in
                _ = host.drawHierarchy(in: host.bounds, afterScreenUpdates: true)
            }
            try image.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("qa-mini-player-glass.png"))
            checks.append("Liquid Glass mini-player passed UIGlassEffect, album tint change, capsule clipping, tab lift, hit tests, previous/play/next and progress")
        }
        bridge.miniState = (false, false, true, false)
        NotificationCenter.default.post(name: .eeveeMiniPlayerChanged, object: nil)
        guard !buttons[0].isEnabled, buttons[1].isEnabled, buttons[1].accessibilityLabel == "Pause",
              !buttons[2].isEnabled else { throw QAFailure(message: "mini-player state or disabled skip mismatch") }
        bridge.miniState = nil
        NotificationCenter.default.post(name: .spicyLyricsPlaybackStateDidChange, object: nil)
        guard controls.alpha == 1, controls.isUserInteractionEnabled, !controls.accessibilityElementsHidden,
              row.superview == nil, controls.arrangedSubviews.count == 3, progress.superview === bar
        else { throw QAFailure(message: "native mini-player not restored on unsupported content") }
        bridge.miniState = (false, true, true, true)
        MiniPlayerTransport.install(in: controller)
        controls.removeFromSuperview()
        let replacement = UIStackView(frame: CGRect(x: 209, y: 6, width: 132, height: 44))
        let toggle = UIButton()
        toggle.accessibilityIdentifier = "now-playing-bar-play-button"
        replacement.addArrangedSubview(toggle)
        bar.addSubview(replacement)
        MiniPlayerTransport.install(in: controller)
        NotificationCenter.default.post(name: .eeveeMiniPlayerChanged, object: nil)
        guard row.superview == nil, controls.alpha == 1, replacement.alpha == 0,
              bar.subviews.filter({ $0 is MiniPlayerTransport }).count == 1
        else { throw QAFailure(message: "stale mini-player survived replacement") }
        checks.append("Mini-player passed previous, pause/play, next, hit testing, 44pt targets, delayed Add, state changes, disabled skips, progress and restoration")
    }
}
