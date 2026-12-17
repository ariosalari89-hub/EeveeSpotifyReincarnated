import UIKit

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
        setSymbol(back, "backward.end.fill", "npb_previous", size: 19)
        setSymbol(forward, "forward.end.fill", "npb_next", size: 19)
        for signal in [Notification.Name.spicyLyricsPlaybackStateDidChange, .eeveeMiniPlayerChanged,
                       UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(update), name: signal, object: nil)
        }
    }
    required init(coder: NSCoder) { fatalError("programmatic controls only") }

    private func setSymbol(_ button: UIButton, _ name: String, _ key: String, size: CGFloat) {
        let symbol = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
        button.setImage(symbol, for: .normal)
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
            setSymbol(play, live.paused ? "play.fill" : "pause.fill", live.paused ? "npb_play" : "npb_pause", size: 22)
        }
        for (button, enabled) in [(back, live.previous), (play, live.toggle), (forward, live.next)] where button.isEnabled != enabled {
            button.isEnabled = enabled
        }
    }
}
