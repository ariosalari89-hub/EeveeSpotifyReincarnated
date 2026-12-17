import UIKit

/// The Documents inventory and Spotify's playable local index are separate.
/// Only Spotify may publish a mapping. A folder listing is never proof of one.
final class LocalAudioIndexRepair {
    typealias Lookup = (String, String?, @escaping (String?) -> Void) -> Void
    enum Trigger: String { case foreground, imported, unsynced, refresh, manual }
    enum Problem: String, Error {
        case disabled = "local_files_repair_disabled"
        case busy = "local_files_repair_busy"
        case unavailable = "local_files_repair_unavailable"
        case empty = "local_files_empty"
    }
    enum Report: Equatable {
        case stopped(Problem)
        case checked(matched: Int, total: Int, signalled: Int)
        var text: String {
            switch self {
            case .stopped(let reason): return reason.rawValue.localized
            case .checked(let matched, let total, _):
                let key = matched == total ? "local_files_repair_matched" : "local_files_repair_partial"
                return String(format: key.localized, matched, total)
            }
        }
    }
    private enum Link { case matched, absent, oldLocation, conflict }
    private let library: LocalAudioLibrary?
    private let queue = DispatchQueue(label: "EeveeSpotify.local-index", qos: .utility)
    private var observers = [NSObjectProtocol]()
    private var current: Task<Void, Never>?
    private var manual = false
    private var offset = 0
    private var lastCheck = Date.distantPast
    private var lastFailure = Date.distantPast
    private var retry: Task<Void, Never>?
    private let interval: UInt64
    var lookup: Lookup?
    var available: () -> Bool = {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    init(library: LocalAudioLibrary?, interval: UInt64 = 600_000_000) {
        self.library = library
        self.interval = interval
    }

    func install(_ service: @escaping Lookup) {
        precondition(Thread.isMainThread)
        guard observers.isEmpty else { return }
        lookup = service
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.protectedDataDidBecomeAvailableNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.schedule(.foreground)
            })
        }
        for name in [UIApplication.willResignActiveNotification, UIApplication.protectedDataWillBecomeUnavailableNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.cancel()
            })
        }
        schedule(.foreground)
    }

    func cancel() {
        precondition(Thread.isMainThread)
        retry?.cancel()
        current?.cancel()
        if current != nil { lastCheck = .distantPast }
        if !manual { current = nil }
    }

    func schedule(_ reason: Trigger, preferred: [URL] = [], completion: ((Report) -> Void)? = nil) {
        precondition(Thread.isMainThread)
        guard !manual, lookup != nil, available() else { completion?(.stopped(.unavailable)); return }
        if reason == .foreground && (current != nil || Date().timeIntervalSince(lastCheck) < 45) { return }
        if reason == .unsynced && Date().timeIntervalSince(lastFailure) < 10 { return }
        if reason == .unsynced { lastFailure = Date() }
        cancel()
        manual = reason == .manual
        current = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let delay = reason == .foreground ? 6 : (reason == .imported ? 2 : 0)
            if delay > 0 { try? await Task.sleep(nanoseconds: self.interval * UInt64(delay)) }
            let result = await self.check(reason, preferred: preferred)
            if !Task.isCancelled || reason == .manual {
                self.current = nil
                self.manual = false
                if !Task.isCancelled { self.lastCheck = Date() }
                completion?(result)
                if !Task.isCancelled && reason != .manual &&
                    (result == .stopped(.unavailable) || result == .stopped(.busy)) {
                    self.retry = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 12_000_000_000)
                        guard !Task.isCancelled, let self = self else { return }
                        _ = await self.check(reason, preferred: preferred)
                    }
                }
            }
        }
    }

    private func validate() throws {
        guard !Task.isCancelled, available(), lookup != nil else { throw Problem.unavailable }
    }

    @MainActor private func read(_ method: String, _ value: String? = nil) async throws -> String {
        try validate()
        guard let service = lookup else { throw Problem.unavailable }
        let reply: String? = await withCheckedContinuation { done in
            service(method, value) { done.resume(returning: $0) }
        }
        try validate()
        guard let reply = reply else { throw Problem.unavailable }
        return reply
    }

    @MainActor private func ready() async throws {
        switch try await read("GetSources") {
        case "enabled": break
        case "disabled": throw Problem.disabled
        default: throw Problem.unavailable
        }
        for _ in 0..<6 {
            switch try await read("GetScannerStatus") {
            case "idle": return
            case "busy": try await Task.sleep(nanoseconds: interval)
            default: throw Problem.unavailable
            }
        }
        throw Problem.busy
    }

    @MainActor private func refresh() async throws {
        try await ready()
        guard try await read("NotifyDefaultSources") == "notified" else { throw Problem.unavailable }
        // Acknowledgement is not completion. Allow the scanner to start,
        // then wait for idle and verify each path again.
        try await Task.sleep(nanoseconds: interval * 2)
        try await ready()
    }

    @MainActor private func background<T>(_ work: @escaping () throws -> T) async throws -> T {
        try validate()
        let value: T = try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try work() }) }
        }
        try validate()
        return value
    }

    @MainActor private func inventory(_ library: LocalAudioLibrary, all: Bool, preferred: [URL]) async throws -> [LocalAudioFile] {
        let start = offset
        let names = Set(preferred.map(\.lastPathComponent))
        let (batch, next) = try await background { () -> ([LocalAudioFile], Int) in
            let urls = try library.candidates()
            if all || urls.count <= 32 { return (urls.compactMap { library.file(at: $0) }, 0) }
            let first = start % urls.count
            let rotated = urls[first...] + urls[..<first]
            var selected = urls.filter { names.contains($0.lastPathComponent) }.prefix(32).map { $0 }
            let count = 32 - selected.count
            selected += rotated.lazy.filter { !names.contains($0.lastPathComponent) }.prefix(count)
            return (selected.compactMap { library.file(at: $0) }, (first + count) % urls.count)
        }
        offset = next
        return batch
    }

    @MainActor private func link(_ file: LocalAudioFile, library: LocalAudioLibrary) async throws -> Link {
        let url = file.fileURL
        var paths = [url.path]
        if url.path.hasPrefix("/private/var/") { paths.append(String(url.path.dropFirst(8))) }
        if url.path.hasPrefix("/var/") { paths.append("/private" + url.path) }
        paths.append(url.absoluteString)
        var result = Link.absent
        for path in paths {
            let uri = try await read("GetLocalFileUri", path)
            if uri.isEmpty { continue }
            guard LocalTrackIdentity(uri) != nil else { throw Problem.unavailable }
            let raw = try await read("GetLocalFilePath", uri)
            if raw.isEmpty { result = .oldLocation; continue }
            let target = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : URL(string: raw)
            guard let target = target, target.isFileURL, (target.host ?? "").isEmpty,
                  target.query == nil, target.fragment == nil else { throw Problem.unavailable }
            return try await background {
                if library.file(at: target) == file { return Link.matched }
                // Duplicate tags can map two real files to one URI. Rewriting
                // either file's metadata will not disambiguate those songs.
                return FileManager.default.fileExists(atPath: target.path) ? .conflict : .oldLocation
            }
        }
        return result
    }

    @MainActor private func inspect(_ files: [LocalAudioFile], library: LocalAudioLibrary) async throws -> [Link] {
        var links = [Link]()
        for (i, file) in files.enumerated() {
            if i > 0 && i % 32 == 0 { try await ready() }
            links.append(try await link(file, library: library))
        }
        return links
    }

    /// Called serially on the main actor. File reads and coordination run on
    /// the utility queue, transport requests complete asynchronously.
    @MainActor
    func check(_ reason: Trigger, preferred: [URL] = []) async -> Report {
        let log = LocalAudioArtworkDiagnostics.shared
        do {
            try validate()
            guard let library = library else { throw Problem.unavailable }
            var files = try await inventory(library, all: reason == .manual, preferred: preferred)
            guard !files.isEmpty else { throw Problem.empty }
            try await ready()
            var links = try await inspect(files, library: library)
            if reason != .foreground || links.contains(where: { $0 != .matched }) {
                try await refresh()
                links = try await inspect(files, library: library)
            }

            var signalled = 0
            // Require a working reference or a confirmed broken reverse link.
            // All-empty/unsupported responses must not touch the whole library.
            if reason == .manual {
                let reference = links.contains(.matched)
                let pending = links.indices.filter { links[$0] == .oldLocation || (reference && links[$0] == .absent) }
                if !pending.isEmpty { try await ready() }
                for i in pending {
                    let file = files[i]
                    let previous = links[i]
                    let verified = try await link(file, library: library)
                    guard verified == previous else { links[i] = verified; continue }
                    if let updated = try await background({ () -> LocalAudioFile? in
                        guard library.signalChange(file) else { return nil }
                        return library.file(at: file.fileURL)
                    }) {
                        files[i] = updated
                        signalled += 1
                    }
                }
                if signalled > 0 {
                    try await refresh()
                    links = try await inspect(files, library: library)
                }
            }
            let matched = links.filter { $0 == .matched }.count
            log.record("native index \(reason.rawValue) matched=\(matched) total=\(files.count) signalled=\(signalled)")
            return .checked(matched: matched, total: files.count, signalled: signalled)
        } catch {
            let problem = (error as? Problem) ?? .unavailable
            if !Task.isCancelled { log.record("native index \(reason.rawValue) \(problem.rawValue)") }
            return .stopped(problem)
        }
    }
}
