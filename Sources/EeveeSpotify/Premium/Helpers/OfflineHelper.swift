import Foundation

class OfflineHelper {
    static private let applicationSupportDirectory = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
    )
    .first!
    
    static private let cachesDirectory = FileManager.default.urls(
        for: .cachesDirectory, in: .userDomainMask
    ).first!
    
    static func resetData(clearCaches: Bool = false) {
        resetData(clearCaches: clearCaches,
                  applicationSupportDirectory: applicationSupportDirectory,
                  cachesDirectory: cachesDirectory)
    }

    static func resetData(clearCaches: Bool = false,
                          applicationSupportDirectory: URL, cachesDirectory: URL) {
        let manager = FileManager.default
        try? manager.removeItem(at: applicationSupportDirectory.appendingPathComponent("remote-config"))
        if clearCaches {
            // Only the explicit cache reset may remove music and its local index.
            try? manager.removeItem(at: applicationSupportDirectory.appendingPathComponent("PersistentCache"))
            try? manager.removeItem(at: cachesDirectory)
        }
    }
}
