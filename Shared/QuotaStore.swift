import Foundation
import Darwin

enum QuotaStore {
    static let folderName = "QuotaPulse"
    static let snapshotFileName = "quota.json"
    static let preferencesFileName = "preferences.json"

    /// Resolves the real user home directory even when running inside App Sandbox (WidgetKit extension).
    static func realUserHomeDirectory() -> URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            let path = String(cString: dir)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var sharedDirectoryURL: URL {
        realUserHomeDirectory()
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    static var snapshotFileURL: URL {
        sharedDirectoryURL.appendingPathComponent(snapshotFileName)
    }

    static var preferencesFileURL: URL {
        sharedDirectoryURL.appendingPathComponent(preferencesFileName)
    }

    static func saveSnapshot(_ snapshot: QuotaSnapshot) {
        let dir = sharedDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: snapshotFileURL, options: .atomic)
        }
    }

    static func loadSnapshot() -> QuotaSnapshot? {
        guard let data = try? Data(contentsOf: snapshotFileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(QuotaSnapshot.self, from: data)
    }

    static func snapshotModificationDate() -> Date? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: snapshotFileURL.path) else {
            return nil
        }
        return attrs[.modificationDate] as? Date
    }

    static func savePreferences(_ prefs: QuotaPreferences) {
        let dir = sharedDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(prefs) {
            try? data.write(to: preferencesFileURL, options: .atomic)
        }
    }

    static func loadPreferences() -> QuotaPreferences {
        guard let data = try? Data(contentsOf: preferencesFileURL),
              let prefs = try? JSONDecoder().decode(QuotaPreferences.self, from: data) else {
            return QuotaPreferences()
        }
        return prefs
    }
}
