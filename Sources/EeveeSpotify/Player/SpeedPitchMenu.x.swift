import Orion
import UIKit

// The native context menu is shared by Home, Search, Library and Now Playing.
// Only the player header enables the additional Speed & pitch controls.
struct SpeedPitchMenuGroup: HookGroup {}
struct PlayerMenuHeaderGroup: HookGroup {}
struct SongPresenterGroup: HookGroup {}

class SpeedPitchPlayerHeaderHook: ClassHook<UIViewController> {
    typealias Group = PlayerMenuHeaderGroup
    static let targetName = "_TtC20NowPlaying_ModesImpl18HeaderElementsUnit"

    func viewDidLayoutSubviews() {
        orig.viewDidLayoutSubviews()
        SpeedPitchMenu.watchMoreButton(in: target)
    }

    func viewDidAppear(_ animated: Bool) {
        orig.viewDidAppear(animated)
        SpeedPitchMenu.watchMoreButton(in: target)
    }
}

class SpeedPitchContextMenuHook: ClassHook<UIViewController> {
    typealias Group = SpeedPitchMenuGroup
    static let targetName = "_TtC24ContextMenu_InternalImpl25ContextMenuViewController"

    func viewDidLayoutSubviews() {
        orig.viewDidLayoutSubviews()
        SpeedPitchMenu.install(in: target)
    }

    func viewDidAppear(_ animated: Bool) {
        orig.viewDidAppear(animated)
        SpeedPitchMenu.install(in: target)
        SpeedPitchMenu.block(of: target)?.refresh()
    }
}

class SongMenuPresenterHook: ClassHook<NSObject> {
    typealias Group = SongPresenterGroup
    static let targetName = "_TtC37ContextMenu_PlatformLegacyAdapterImpl9Presenter"

    func presentWithSenderView(_ view: UIView?, animated: Bool) {
        SongMenuSelection.presenting(target, in: view)
        orig.presentWithSenderView(view, animated: animated)
    }
    func presentWithSenderView(_ view: UIView?, animated: Bool, interactionLoggingResult result: AnyObject?) {
        SongMenuSelection.presenting(target, in: view)
        orig.presentWithSenderView(view, animated: animated, interactionLoggingResult: result)
    }
    func presentWithSenderView(_ view: UIView?, animated: Bool, interactionLoggingResult result: AnyObject?, enableContextualActionsLogging log: Bool) {
        SongMenuSelection.presenting(target, in: view)
        orig.presentWithSenderView(view, animated: animated, interactionLoggingResult: result, enableContextualActionsLogging: log)
    }
    func presentWithSourceView(_ view: UIView?, sourceRect rect: CGRect, animated: Bool) {
        SongMenuSelection.presenting(target, in: view)
        orig.presentWithSourceView(view, sourceRect: rect, animated: animated)
    }
    func presentWithSourceView(_ view: UIView?, sourceRect rect: CGRect, animated: Bool, interactionLoggingResult result: AnyObject?) {
        SongMenuSelection.presenting(target, in: view)
        orig.presentWithSourceView(view, sourceRect: rect, animated: animated, interactionLoggingResult: result)
    }
    func presentWithSourceView(_ view: UIView?, sourceRect rect: CGRect, animated: Bool, interactionLoggingResult result: AnyObject?, enableContextualActionsLogging log: Bool) {
        SongMenuSelection.presenting(target, in: view)
        orig.presentWithSourceView(view, sourceRect: rect, animated: animated, interactionLoggingResult: result, enableContextualActionsLogging: log)
    }
}

extension SpeedPitchMenu {
    static func activate() {
        guard NSClassFromString(SpeedPitchContextMenuHook.targetName) != nil else { return }
        if NSClassFromString(SpeedPitchPlayerHeaderHook.targetName) != nil { PlayerMenuHeaderGroup().activate() }
        if NSClassFromString(SongMenuPresenterHook.targetName) != nil { SongPresenterGroup().activate() }
        SpeedPitchMenuGroup().activate()
    }
}
