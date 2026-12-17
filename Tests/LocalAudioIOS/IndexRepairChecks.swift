import UIKit

@MainActor
extension QAAppDelegate {
    func verifyLocalIndex(_ list: UITableView, copied: URL) async throws {
        mark("Checking native index recovery and guarded manual repair")
        let model = LocalFilesImportModel.shared
        let library = LocalAudioLibrary(directory: documents)
        let agent = LocalAudioIndexRepair(library: library, interval: 1_000_000)
        let url = copied.resolvingSymlinksInPath()
        let saved = try Data(contentsOf: url)
        let files = FileManager.default
        try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: url.path)
        guard let original = library.file(at: url) else { throw Failure(description: "fixture missing") }
        let uri = "spotify:local:Fixture::Picked+song:0"
        var live = false
        var source = "enabled", status = "idle"
        var calls = [String]()
        var notices = 0, linkOn = 1
        var reverse: String? = ""
        var missing = false
        var opaque = false
        let service: LocalAudioIndexRepair.Lookup = { method, value, reply in
            calls.append(method)
            switch method {
            case "GetSources": reply(source)
            case "GetScannerStatus": reply(status)
            case "NotifyDefaultSources":
                notices += 1
                if notices == linkOn { live = true }
                reply("notified")
            case "GetLocalFileUri":
                if opaque { reply(nil); return }
                reply((!missing || live) && value == url.path ? uri : "")
            case "GetLocalFilePath": reply(value == uri ? (live ? url.absoluteString : reverse) : nil)
            default: reply(nil)
            }
        }
        agent.lookup = service
        agent.available = { false }
        var result = await agent.check(.manual)
        try expect(result == .stopped(.unavailable) && calls.isEmpty, "access attempted while locked")
        agent.available = { true }
        source = "disabled"
        result = await agent.check(.manual)
        try expect(result == .stopped(.disabled) && calls == ["GetSources"], "source was changed or scanned")
        source = "enabled"
        status = "busy"
        result = await agent.check(.unsynced)
        try expect(result == .stopped(.busy) && notices == 0, "busy scanner refreshed")
        status = "idle"
        opaque = true
        result = await agent.check(.manual)
        try expect(result == .stopped(.unavailable) && notices == 0, "transport failure treated as a missing file")
        opaque = false
        missing = true
        result = await agent.check(.foreground)
        try expect(result == .checked(matched: 1, total: 1, signalled: 0) && notices == 1,
                   "missing forward mapping did not recover after native rescan")
        result = await agent.check(.foreground)
        try expect(notices == 1, "healthy scan needlessly repeated")
        result = await agent.check(.unsynced)
        try expect(notices == 2 && library.file(at: url) == original, "availability failure did not request read-only refresh")
        live = false
        result = await agent.check(.manual)
        try expect(result == .checked(matched: 0, total: 1, signalled: 0) && library.file(at: url) == original,
                   "all-empty replies modified the library or claimed a match")
        missing = false
        reverse = documents.appendingPathComponent("stale-container/Picked song.wav").path
        linkOn = notices + 2
        result = await agent.check(.manual)
        let bytes = try Data(contentsOf: url)
        try expect(result == .checked(matched: 1, total: 1, signalled: 1) && bytes == saved &&
                   library.file(at: url)?.id == original.id, "stale reverse mapping did not recover safely")
        let after = library.file(at: url)
        live = false
        reverse = copied.deletingLastPathComponent().path
        result = await agent.check(.manual)
        try expect(result == .checked(matched: 0, total: 1, signalled: 0) && library.file(at: url) == after,
                   "collision with another location must not change timestamps")
        agent.lookup = { method, value, done in
            if method == "GetScannerStatus" { agent.available = { false } }
            service(method, value, done)
        }
        let beforeLock = notices
        result = await agent.check(.manual)
        try expect(result == .stopped(.unavailable) && notices == beforeLock, "scanner request after loss of access")
        agent.lookup = nil

        // Exercise the real settings row and shared model, not a second UI.
        live = false
        missing = true
        linkOn = notices + 1
        model.index.lookup = service
        defer { model.index.lookup = nil }
        try tap("local_files_repair", in: list)
        try expect(model.state.isRepairing && model.state.isBusy, "manual operation did not protect the inventory")
        try tap("local_files_repair", in: list)
        try await waitUntil("manual repair result did not report verified paths") {
            !model.state.isBusy && !model.state.isLoadingFiles &&
                cell("local_files_repair", in: list)?.accessibilityValue?.contains("matched 1 of 1") == true
        }
        try expect(notices == linkOn && library.file(at: url) == after, "repeated taps started duplicate repair")
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        try await capture("repair")
    }
}
