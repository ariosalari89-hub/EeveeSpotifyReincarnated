import Foundation

let root = FileManager.default.temporaryDirectory.appendingPathComponent("eevee-reset-\(UUID())")
defer { try? FileManager.default.removeItem(at: root) }
let support = root.appendingPathComponent("Library/Application Support")
let caches = root.appendingPathComponent("Library/Caches")
let audio = support.appendingPathComponent("PersistentCache/Storage/audio.bin")
let index = support.appendingPathComponent("PersistentCache/local-files-index.bin")
let volatile = caches.appendingPathComponent("VolatileCache/audio.bin")
let localFile = root.appendingPathComponent("Documents/Imported.m4a")
let configuration = support.appendingPathComponent("remote-config/flags.bin")
let contents = Data("fixture-content".utf8)
for file in [audio, index, volatile, localFile, configuration] {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try contents.write(to: file)
}
OfflineHelper.resetData(applicationSupportDirectory: support, cachesDirectory: caches)
guard [audio, index, volatile, localFile].allSatisfy({ (try? Data(contentsOf: $0)) == contents }) else {
    fputs("FAIL a settings change removed music or its local index\n", stderr)
    exit(1)
}
precondition(!FileManager.default.fileExists(atPath: configuration.path))
print("PASS settings refresh preserves audio, local-file index and Documents")
OfflineHelper.resetData(clearCaches: true, applicationSupportDirectory: support, cachesDirectory: caches)
precondition(!FileManager.default.fileExists(atPath: audio.path))
precondition(!FileManager.default.fileExists(atPath: caches.path))
let retainedLocalFile = try Data(contentsOf: localFile)
precondition(retainedLocalFile == contents)
print("PASS explicit cache reset retains imported source files")
