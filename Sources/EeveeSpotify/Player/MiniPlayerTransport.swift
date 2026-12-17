import UIKit
import CoreText

/// Match the compact player's 24pt Spotify artwork inside its 44pt touch
/// targets. Using the font's own em square preserves the play triangle's
/// optical offset and the space between the pause bars.
private enum MiniPlayerIcon: String, CaseIterable {
    case previous = "skip-back24"
    case play = "play24"
    case pause = "pause24"
    case next = "skip-forward24"

    private static let size = CGSize(width: 24, height: 24)
    private static let images: [MiniPlayerIcon: UIImage] = {
        // The font is shipped by SpotifyShared. Read it directly without
        // registering or substituting a font elsewhere in the application.
        let url = Bundle.main.bundleURL.appendingPathComponent("Frameworks/SpotifyShared.framework/Fonts.bundle/spoticon.ttf")
        let font = CGDataProvider(url: url as CFURL).flatMap { CGFont($0) }
            .map { CTFontCreateWithGraphicsFont($0, size.height, nil, nil) }
        let renderer = UIGraphicsImageRenderer(size: size)
        var result = [MiniPlayerIcon: UIImage]()
        for icon in allCases {
            let path = font.flatMap { icon.spotifyPath($0) } ?? icon.fallbackPath
            result[icon] = renderer.image { output in
                output.cgContext.setFillColor(UIColor.white.cgColor)
                output.cgContext.addPath(path)
                output.cgContext.fillPath()
            }.withRenderingMode(.alwaysTemplate)
        }
        return result
    }()

    var image: UIImage? { Self.images[self] }

    private func spotifyPath(_ font: CTFont) -> CGPath? {
        let glyph = CTFontGetGlyphWithName(font, rawValue as CFString)
        guard glyph != 0, let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
        let box = path.boundingBoxOfPath
        guard (13...17).contains(box.width), (16...19).contains(box.height),
              abs(box.midY - 12) < 1, abs(box.midX - 12) < 2 else { return nil }
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: Self.size.height)
        return path.copy(using: &flip)
    }

    // The standalone simulator and hosts without SpotifyShared use the same
    // ink dimensions. Do not let system symbol weight change the layout.
    private var fallbackPath: CGPath {
        let path = UIBezierPath()
        func bar(_ x: CGFloat, _ width: CGFloat) {
            path.append(UIBezierPath(roundedRect: CGRect(x: x, y: 3, width: width, height: 18), cornerRadius: 0.7))
        }
        if self == .pause {
            bar(5, 4)
            bar(15, 4)
        } else {
            let edge: CGFloat = self == .play ? 6 : 4
            path.move(to: CGPoint(x: edge, y: 4.25))
            path.addQuadCurve(to: CGPoint(x: edge + 1, y: 3.66), controlPoint: CGPoint(x: edge, y: 3.08))
            if self == .play {
                path.addLine(to: CGPoint(x: 20.48, y: 11.4))
                path.addQuadCurve(to: CGPoint(x: 20.48, y: 12.6), controlPoint: CGPoint(x: 21.4, y: 12))
            } else {
                path.addLine(to: CGPoint(x: 17, y: 10.5))
                path.addLine(to: CGPoint(x: 17, y: 13.5))
            }
            path.addLine(to: CGPoint(x: edge + 1, y: 20.34))
            path.addQuadCurve(to: CGPoint(x: edge, y: 19.75), controlPoint: CGPoint(x: edge, y: 20.92))
            path.close()
            if self != .play { bar(17, 3) }
            if self == .previous { path.apply(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 24, ty: 0)) }
        }
        return path.cgPath
    }
}

/// Installed only in the compact Now Playing content controller. The original
/// stack still participates in layout, so late Add/Connect updates stay native.
final class MiniPlayerTransport: UIStackView {
    private static var key: UInt8 = 0
    private static var installedKey: UInt8 = 0
    private weak var native: UIStackView?
    private var saved: (alpha: CGFloat, interactive: Bool, hidden: Bool)?
    private var reservation: NSLayoutConstraint?
    private let back = UIButton(type: .system)
    private let play = UIButton(type: .system)
    private let forward = UIButton(type: .system)
    private var paused: Bool?

    static func install(in controller: UIViewController) {
        guard let root = controller.viewIfLoaded else { return }
        var stack: UIStackView?
        if let cls = object_getClass(controller),
           let ivar = class_getInstanceVariable(cls, "$__lazy_storage_$_controlsStackView") {
            stack = object_getIvar(controller, ivar) as? UIStackView
        }
        if stack == nil {
            var view = root.eeveeFirst(UIView.self, where: {
                $0.accessibilityIdentifier == "now-playing-bar-play-button"
            })?.superview
            while let item = view, item !== root {
                if let candidate = item as? UIStackView, candidate.axis == .horizontal,
                   candidate.bounds.width < root.bounds.width * 0.7 {
                    stack = candidate
                    break
                }
                view = item.superview
            }
        }
        // A new controls stack can arrive while the old one is still retained
        // by a transition. Retire its observer and width reservation together.
        let previous = objc_getAssociatedObject(root, &installedKey) as? MiniPlayerTransport
        guard let controls = stack, controls.isDescendant(of: root) else {
            previous?.retire()
            objc_setAssociatedObject(root, &installedKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return
        }
        if previous?.native !== controls {
            previous?.retire()
            objc_setAssociatedObject(root, &installedKey, attach(to: controls), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        } else {
            previous?.update()
        }
    }

    @discardableResult
    static func attach(to controls: UIStackView) -> MiniPlayerTransport {
        let row: MiniPlayerTransport
        if let existing = objc_getAssociatedObject(controls, &key) as? MiniPlayerTransport {
            row = existing
        } else {
            row = MiniPlayerTransport(frame: .zero)
            row.native = controls
            objc_setAssociatedObject(controls, &key, row, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        row.update()
        return row
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        alignment = .fill
        distribution = .fillEqually
        semanticContentAttribute = .playback
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = "eevee-mini-transport"
        for (button, command) in [(back, "previous"), (play, "togglePlay"), (forward, "next")] {
            button.accessibilityIdentifier = "eevee-mini-" + command
            button.tintColor = .white
            button.semanticContentAttribute = .playback
            button.addAction(UIAction { [weak self] _ in
                _ = SpicyLyricsPlaybackBridge.shared.performMiniCommand(command)
                self?.update()
            }, for: .touchUpInside)
            addArrangedSubview(button)
        }
        setIcon(back, .previous, "npb_previous")
        setIcon(forward, .next, "npb_next")
        for signal in [Notification.Name.spicyLyricsPlaybackStateDidChange, .eeveeMiniPlayerChanged,
                       UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(update), name: signal, object: nil)
        }
    }
    required init(coder: NSCoder) { fatalError("programmatic controls only") }

    private func setIcon(_ button: UIButton, _ icon: MiniPlayerIcon, _ key: String) {
        button.setImage(icon.image, for: .normal)
        button.accessibilityLabel = key.localized
    }

    private func retire() {
        restore()
        if let native { objc_setAssociatedObject(native, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
        native = nil
        NotificationCenter.default.removeObserver(self)
    }

    private func restore() {
        if let native, let saved {
            native.alpha = saved.alpha
            native.isUserInteractionEnabled = saved.interactive
            native.accessibilityElementsHidden = saved.hidden
        }
        saved = nil
        reservation?.isActive = false
        reservation = nil
        removeFromSuperview()
    }

    @objc private func update() {
        guard let native, let parent = native.superview, native.window != nil,
              native.axis == .horizontal, !native.isHidden,
              let live = SpicyLyricsPlaybackBridge.shared.miniPlayerState() else {
            if saved != nil { restore() }
            return
        }
        if superview !== parent {
            if saved != nil { restore() }
            saved = (native.alpha, native.isUserInteractionEnabled, native.accessibilityElementsHidden)
            parent.addSubview(self)
            let space = native.widthAnchor.constraint(greaterThanOrEqualToConstant: 132)
            space.priority = UILayoutPriority(999)
            reservation = space
            NSLayoutConstraint.activate([
                space, trailingAnchor.constraint(equalTo: native.trailingAnchor),
                centerYAnchor.constraint(equalTo: native.centerYAnchor),
                widthAnchor.constraint(equalToConstant: 132), heightAnchor.constraint(equalToConstant: 44)
            ])
        }
        if native.alpha != 0 { native.alpha = 0 }
        if native.isUserInteractionEnabled { native.isUserInteractionEnabled = false }
        if !native.accessibilityElementsHidden { native.accessibilityElementsHidden = true }
        if paused != live.paused {
            paused = live.paused
            setIcon(play, live.paused ? .play : .pause, live.paused ? "npb_play" : "npb_pause")
        }
        for (button, enabled) in [(back, live.previous), (play, live.toggle), (forward, live.next)] where button.isEnabled != enabled {
            button.isEnabled = enabled
        }
    }
}
