import UIKit

extension QARunner {
    func testMiniPlayer() throws {
        let bridge = SpicyLyricsPlaybackBridge.shared
        let controller = UIViewController()
        let bar = controller.view!
        bar.frame = CGRect(x: 0, y: 90, width: 350, height: 56)
        source.view.addSubview(bar)
        defer { bar.removeFromSuperview(); bridge.miniState = nil }
        bar.layer.cornerRadius = 28
        bar.clipsToBounds = true
        bar.backgroundColor = UIColor(red: 0.13, green: 0.19, blue: 0.17, alpha: 1)
        let title = UILabel(frame: CGRect(x: 22, y: 0, width: 170, height: 54))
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
        bridge.miniState = (false, false, true, false)
        NotificationCenter.default.post(name: .eeveeMiniPlayerChanged, object: nil)
        guard !buttons[0].isEnabled, buttons[1].isEnabled, buttons[1].accessibilityLabel == "Pause",
              !buttons[2].isEnabled else { throw QAFailure(message: "mini-player state or disabled skip mismatch") }
        bridge.miniState = nil
        NotificationCenter.default.post(name: .spicyLyricsPlaybackStateDidChange, object: nil)
        guard controls.alpha == 1, controls.isUserInteractionEnabled, !controls.accessibilityElementsHidden,
              row.superview == nil, controls.arrangedSubviews.count == 3, progress.superview === bar
        else { throw QAFailure(message: "native mini-player not restored on unsupported content") }
        checks.append("Mini-player passed previous, pause/play, next, hit testing, 44pt targets, delayed Add, state changes, disabled skips, progress and restoration")
    }
}
