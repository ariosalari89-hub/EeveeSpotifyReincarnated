import Foundation

func runLocalRepairChecks() throws {
    try withDirectories { input, output in
        let original = input.appendingPathComponent("A + B # é.wav")
        try makeAudio(at: original)
        let originalBytes = try Data(contentsOf: original)
        let result = LocalAudioImporter(directory: output).importFiles([original])
        guard let url = result.first?.fileURL else { throw TestFailure(description: "repair input unavailable") }
        let library = LocalAudioLibrary(directory: output)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: url.path)
        guard let imported = library.file(at: url) else { throw TestFailure(description: "missing real audio") }
        try expect(library.signalChange(imported), "missing song did not signal a filesystem change")
        guard let current = library.file(at: url) else { throw TestFailure(description: "repair lost file") }
        let repaired = try Data(contentsOf: url), source = try Data(contentsOf: original)
        try expect(current.id == imported.id && current.name == imported.name && current.modified > imported.modified &&
                   current.created == imported.created && current.size == imported.size &&
                   source == originalBytes && repaired == originalBytes, "repair must preserve identity, names and bytes")
        try expect(!library.signalChange(imported), "stale inventory must not be touched")
        let alias = output.appendingPathComponent("link.wav")
        try FileManager.default.linkItem(at: url, to: alias)
        try expect(!library.signalChange(current), "a hard link cannot be touched")
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: original)
        try expect(!library.signalChange(current), "symlink redirected a repair")
        let final = try Data(contentsOf: original)
        try expect(final == originalBytes, "source bytes changed")
        print("PASS: repair re-signals a stale import without renaming, replacing or changing audio")
        print("PASS: repair declines stale snapshots, hard links and symlink replacements")
    }
}
