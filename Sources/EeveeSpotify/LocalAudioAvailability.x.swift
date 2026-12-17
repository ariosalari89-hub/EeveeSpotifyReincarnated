import Foundation
import Orion
import EeveeSpotifyC

struct LocalAudioAvailabilityGroup: HookGroup {}

class LocalAudioUnsyncedHook: ClassHook<NSObject> {
    typealias Group = LocalAudioAvailabilityGroup
    static let targetName = "SPTPlaybackErrorDialogsImplementation"

    func showLocalTrackUnsynced() {
        orig.showLocalTrackUnsynced()
        DispatchQueue.main.async {
            LocalFilesImportModel.shared.index.schedule(.unsynced)
        }
    }
}

func activateLocalAudioIndexRepair() {
    if let type = NSClassFromString("SPTPlaybackErrorDialogsImplementation"),
       let method = class_getInstanceMethod(type, NSSelectorFromString("showLocalTrackUnsynced")),
       method_getNumberOfArguments(method) == 2, let encoding = method_getTypeEncoding(method),
       String(cString: encoding).hasPrefix("v") {
        LocalAudioAvailabilityGroup().activate()
    }
    DispatchQueue.main.async {
        let model = LocalFilesImportModel.shared
        let index = model.index
        let active = index.available
        index.available = { [weak model] in
            guard let state = model?.state else { return false }
            return !state.isImporting && state.changingFileID == nil && active()
        }
        index.install { method, value, done in EeveeLocalFilesLookup(method, value, done) }
    }
}
