import Foundation
import CryptoKit

// MARK: - Data types

struct FileEntry: Codable, Equatable {
    let path: String      // relative to the library folder
    let size: Int64
    let modified: Double  // seconds since 1970
    let sha256: String
}

/// Written into every backup folder. Its presence is how the app knows a folder
/// is one of its own (and therefore safe to delete when pruning old backups).
struct BackupMarker: Codable {
    var app: String
    var formatVersion: Int
    var createdAt: Date
    var sourcePath: String
    var totalBytes: Int64
    var files: [FileEntry]
}

struct BackupInfo: Identifiable {
    let url: URL
    let marker: BackupMarker
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

enum BackupOutcome {
    case created(BackupInfo, deleted: Int)
    case noChanges
    case skippedResolveOpen
}

enum BackupError: LocalizedError {
    case sourceMissing(String)
    case destinationMissing(String)
    case overlappingFolders
    case unreadable(String)
    case notEnoughSpace(needed: Int64, available: Int64)
    case libraryChangedDuringCopy
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .sourceMissing(let p):
            return "Can't find the Resolve library folder: \(p)"
        case .destinationMissing(let p):
            return "Can't find the backup folder (is the cloud drive mounted?): \(p)"
        case .overlappingFolders:
            return "The backup folder and the library folder overlap. Pick separate folders."
        case .unreadable(let p):
            return "Couldn't read: \(p)"
        case .notEnoughSpace(let needed, let available):
            let f = ByteCountFormatter()
            return "Not enough space for the backup: need \(f.string(fromByteCount: needed)), have \(f.string(fromByteCount: available))."
        case .libraryChangedDuringCopy:
            return "The library changed while it was being copied. The partial copy was removed. It will try again next time."
        case .verificationFailed:
            return "The copy didn't match the original. The partial copy was removed."
        }
    }
}

// MARK: - Engine

/// Does all file work. Runs on a background queue; never touches UI.
final class BackupEngine {
    static let markerAppID = "ResolveBackup"   // never change: identifies our folders (kept from the old working name)
    static let markerName = ".resolvebackup.json"
    static let tempPrefix = ".resolvebackup-inprogress-"
    static let latestSuffix = "_LATEST"

    private let fm = FileManager.default

    // MARK: Backup

    /// - force: make a copy even if nothing has changed (Back Up Now).
    /// - resolveRunning: checked before and after copying.
    func run(_ cfg: BackupConfig, force: Bool, resolveRunning: () -> Bool) throws -> BackupOutcome {
        let source = cfg.source.standardizedFileURL
        let dest = cfg.destination.standardizedFileURL
        try validate(source: source, dest: dest)

        if resolveRunning() { return .skippedResolveOpen }

        cleanupTempFolders(in: dest)

        let existing = listBackups(in: dest)
        let latest = existing.first
        var previous: [String: FileEntry] = [:]
        for entry in latest?.marker.files ?? [] { previous[entry.path] = entry }

        let entries = try scan(source, previous: previous)

        if !force, let latest = latest, Self.sameContent(entries, latest.marker.files) {
            Log.write("No changes since \(latest.name)")
            return .noChanges
        }

        let totalBytes = entries.reduce(Int64(0)) { $0 + $1.size }
        try checkSpace(at: dest, needed: totalBytes)

        let now = Date()
        let stamp = Self.stamp(now)
        let temp = dest.appendingPathComponent(Self.tempPrefix + stamp + "-" + String(UUID().uuidString.prefix(6)))

        do {
            Log.write("Copying library to \(temp.lastPathComponent)")
            try fm.copyItem(at: source, to: temp)

            if resolveRunning() {
                Log.write("Resolve opened during copy. Discarding partial copy.")
                try? fm.removeItem(at: temp)
                return .skippedResolveOpen
            }

            // Verify: every file in the copy must match the original byte-for-byte (by hash).
            let copied = try scan(temp, previous: [:])
            if !Self.sameContent(copied, entries) {
                let recheck = try scan(source, previous: [:])
                if !Self.sameContent(recheck, entries) { throw BackupError.libraryChangedDuringCopy }
                throw BackupError.verificationFailed
            }

            let marker = BackupMarker(app: Self.markerAppID, formatVersion: 1, createdAt: now,
                                      sourcePath: source.path, totalBytes: totalBytes, files: entries)
            try Self.encoder().encode(marker).write(to: temp.appendingPathComponent(Self.markerName), options: .atomic)

            // Rename into place. The cloud client only now sees a finished folder name.
            let final = uniqueFinalURL(in: dest, stamp: stamp)
            try fm.moveItem(at: temp, to: final)
            Log.write("Backup created: \(final.lastPathComponent)")

            // Remove _LATEST from older backups (rename only, contents untouched).
            for backup in existing where backup.name.hasSuffix(Self.latestSuffix) {
                let plainName = String(backup.name.dropLast(Self.latestSuffix.count))
                let target = dest.appendingPathComponent(plainName)
                if !fm.fileExists(atPath: target.path) {
                    try? fm.moveItem(at: backup.url, to: target)
                }
            }

            // Retention: keep the newest N. Only folders with our marker are ever considered.
            var deleted = 0
            for old in listBackups(in: dest).dropFirst(max(1, cfg.keepCount)) {
                do {
                    try fm.removeItem(at: old.url)
                    deleted += 1
                    Log.write("Deleted old backup: \(old.name)")
                } catch {
                    Log.write("Couldn't delete old backup \(old.name): \(error.localizedDescription)")
                }
            }

            return .created(BackupInfo(url: final, marker: marker), deleted: deleted)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    // MARK: Restore

    /// Copies a backup into `folder` as a new library folder. Never overwrites anything.
    func restore(_ backup: BackupInfo, into folder: URL) throws -> URL {
        let libraryName = URL(fileURLWithPath: backup.marker.sourcePath).lastPathComponent
        var stamp = backup.name
        if stamp.hasSuffix(Self.latestSuffix) { stamp = String(stamp.dropLast(Self.latestSuffix.count)) }

        let baseName = "\(libraryName) (restored \(stamp))"
        var target = folder.appendingPathComponent(baseName)
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(baseName) \(n)")
            n += 1
        }

        Log.write("Restoring \(backup.name) to \(target.path)")
        try fm.copyItem(at: backup.url, to: target)
        try? fm.removeItem(at: target.appendingPathComponent(Self.markerName))
        Log.write("Restore finished")
        return target
    }

    // MARK: Listing

    /// All backups made by this app in `dest`, newest first.
    func listBackups(in dest: URL) -> [BackupInfo] {
        guard let items = try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
            return []
        }
        var result: [BackupInfo] = []
        for url in items {
            if url.lastPathComponent.hasPrefix(Self.tempPrefix) { continue }
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let markerURL = url.appendingPathComponent(Self.markerName)
            guard let data = try? Data(contentsOf: markerURL),
                  let marker = try? Self.decoder().decode(BackupMarker.self, from: data),
                  marker.app == Self.markerAppID else { continue }
            result.append(BackupInfo(url: url, marker: marker))
        }
        return result.sorted { $0.marker.createdAt > $1.marker.createdAt }
    }

    // MARK: Helpers

    private func validate(source: URL, dest: URL) throws {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue else {
            throw BackupError.sourceMissing(source.path)
        }
        isDir = false
        guard fm.fileExists(atPath: dest.path, isDirectory: &isDir), isDir.boolValue else {
            throw BackupError.destinationMissing(dest.path)
        }
        if PathCheck.isInside(dest.path, source.path) || PathCheck.isInside(source.path, dest.path) {
            throw BackupError.overlappingFolders
        }
    }

    /// Leftovers from an interrupted backup (sleep, crash, quit mid-copy).
    private func cleanupTempFolders(in dest: URL) {
        guard let items = try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil, options: []) else { return }
        for url in items where url.lastPathComponent.hasPrefix(Self.tempPrefix) {
            try? fm.removeItem(at: url)
            Log.write("Removed unfinished backup: \(url.lastPathComponent)")
        }
    }

    private func checkSpace(at dest: URL, needed: Int64) throws {
        let values = try? dest.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values?.volumeAvailableCapacityForImportantUsage, available > 0,
           available < needed + needed / 10 {
            throw BackupError.notEnoughSpace(needed: needed, available: available)
        }
    }

    private func uniqueFinalURL(in dest: URL, stamp: String) -> URL {
        var base = stamp
        var n = 2
        while fm.fileExists(atPath: dest.appendingPathComponent(base).path)
                || fm.fileExists(atPath: dest.appendingPathComponent(base + Self.latestSuffix).path) {
            base = "\(stamp)-\(n)"
            n += 1
        }
        return dest.appendingPathComponent(base + Self.latestSuffix)
    }

    /// Lists every file with size, date and SHA-256. Reuses the previous hash when
    /// size and date are unchanged, so routine checks are fast.
    func scan(_ root: URL, previous: [String: FileEntry]) throws -> [FileEntry] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                             options: [.producesRelativePathURLs], errorHandler: nil) else {
            throw BackupError.unreadable(root.path)
        }
        var result: [FileEntry] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name == ".DS_Store" || name == Self.markerName { continue }
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { continue }

            let relative = url.relativePath
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0

            let hash: String
            if let prev = previous[relative], prev.size == size, prev.modified == modified {
                hash = prev.sha256
            } else {
                hash = try Self.sha256(of: url)
            }
            result.append(FileEntry(path: relative, size: size, modified: modified, sha256: hash))
        }
        return result.sorted { $0.path < $1.path }
    }

    /// Same files with the same contents (dates ignored).
    static func sameContent(_ a: [FileEntry], _ b: [FileEntry]) -> Bool {
        guard a.count == b.count else { return false }
        let sa = a.sorted { $0.path < $1.path }
        let sb = b.sorted { $0.path < $1.path }
        for (x, y) in zip(sa, sb) where x.path != y.path || x.size != y.size || x.sha256 != y.sha256 {
            return false
        }
        return true
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data = try autoreleasepool {
                try handle.read(upToCount: 4 * 1024 * 1024) ?? Data()
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmm"
        return f.string(from: date)
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
