import Orion
import UIKit

// puts SpeedPitchMenuView into the full-screen player's ⋯ menu. the menu is Spotify's context menu sheet,
// whose rows come from item factories with no way in, so the row goes into its table's header (or footer).
// every sheet uses the same controller, so only the menu that comes up just after a tap on the player's ⋯
// gets it, not the sleep timer or other sheets the player opens.
struct SpeedPitchMenuGroup: HookGroup {}

class SpeedPitchPlayerHeaderHook: ClassHook<UIViewController> {
    typealias Group = SpeedPitchMenuGroup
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

extension SpeedPitchMenu {
    static func activate() {
        let missing = [SpeedPitchPlayerHeaderHook.targetName, SpeedPitchContextMenuHook.targetName].filter { NSClassFromString($0) == nil }
        guard missing.isEmpty else {
            eeveeLog("[EeveeSpotify][SpeedPitch] menu skipped, missing %@", missing.joined(separator: ", "))
            return
        }
        SpeedPitchMenuGroup().activate()
    }
}
