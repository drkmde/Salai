import Foundation
import CryptoKit

// MARK: - Data types

struct FileEntry: Codable, Equatable {
    let path: String      // relative to the library folder
    let size: Int64
    let modified: Double  // seconds since 1970
    let sha256: String
    let md5: String?      // only when the MD5 checksum option is on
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
    // Format 2 and later. Both are relative to the backup folder.
    var libraryPath: String?   // the library folder, e.g. "My Library"
    var contentPath: String?   // where the backed-up folder was copied, e.g. "My Library"
}

struct BackupInfo: Identifiable {
    let url: URL
    let marker: BackupMarker
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var hasMD5: Bool { marker.files.contains { $0.md5 != nil } }

    /// The copy of the backed-up folder. Format 1 backups are the copy itself.
    var contentURL: URL {
        if let path = marker.contentPath { return url.appendingPathComponent(path) }
        return url
    }
}

enum BackupOutcome {
    case created(BackupInfo, deleted: Int)
    case noChanges
    case skippedResolveOpen
}

enum BackupPhase: String {
    case checking = "Checking for changes…"
    case copying = "Copying library…"
    case verifying = "Verifying copy…"
    case finishing = "Finishing up…"
}

struct VerifyReport {
    let fileCount: Int
    let usedMD5: Bool
    let problems: [String]
    var ok: Bool { problems.isEmpty }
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
    static let checksumName = "checksums.md5"
    static let tempPrefix = ".resolvebackup-inprogress-"
    static let latestSuffix = "_LATEST"

    private let fm = FileManager.default

    // MARK: Backup

    /// - force: make a copy even if nothing has changed (Back Up Now).
    /// - resolveRunning: checked before and after copying.
    /// - phase: called (on this background thread) as the backup moves through its stages.
    func run(_ cfg: BackupConfig, force: Bool,
             resolveRunning: () -> Bool,
             phase: (BackupPhase) -> Void) throws -> BackupOutcome {
        let source = cfg.source.standardizedFileURL
        let dest = cfg.destination.standardizedFileURL
        try validate(source: source, dest: dest)

        if resolveRunning() { return .skippedResolveOpen }

        phase(.checking)
        cleanupTempFolders(in: dest)

        let existing = listBackups(in: dest)
        let latest = existing.first
        var previous: [String: FileEntry] = [:]
        for entry in latest?.marker.files ?? [] { previous[entry.path] = entry }

        let entries = try scan(source, previous: previous, md5: cfg.useMD5)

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
            phase(.copying)
            // Layout:  <backup>/<Library folder>/Resolve Projects/...
            // The library folder sits inside the backup untouched, so it can be copied straight back.
            let layout = Self.snapshotLayout(for: source)
            let content = temp.appendingPathComponent(layout.contentPath)
            Log.write("Copying library to \(temp.lastPathComponent)/\(layout.contentPath)")
            try fm.createDirectory(at: content.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: content)

            if resolveRunning() {
                Log.write("Resolve opened during copy. Discarding partial copy.")
                try? fm.removeItem(at: temp)
                return .skippedResolveOpen
            }

            // Verify: read every copied file back and compare hashes with the original.
            // SHA-256 always; MD5 as well when the option is on.
            phase(.verifying)
            let copied = try scan(content, previous: [:], md5: cfg.useMD5)
            if !Self.sameContent(copied, entries) {
                let recheck = try scan(source, previous: [:], md5: cfg.useMD5)
                if !Self.sameContent(recheck, entries) { throw BackupError.libraryChangedDuringCopy }
                throw BackupError.verificationFailed
            }
            Log.write("Verified \(entries.count) files (SHA-256\(cfg.useMD5 ? " + MD5" : ""))")

            phase(.finishing)
            if cfg.useMD5 {
                try Self.checksumFileText(entries, prefix: layout.contentPath).write(to: temp.appendingPathComponent(Self.checksumName),
                                                          atomically: true, encoding: .utf8)
            }
            let marker = BackupMarker(app: Self.markerAppID, formatVersion: 2, createdAt: now,
                                      sourcePath: source.path, totalBytes: totalBytes, files: entries,
                                      libraryPath: layout.libraryPath, contentPath: layout.contentPath)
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

    // MARK: Verify an existing backup

    /// Re-reads every file in a backup and compares it with the hashes recorded when it was made.
    /// Catches anything that has changed or gone missing since (e.g. a sync problem).
    func verify(_ backup: BackupInfo) throws -> VerifyReport {
        let useMD5 = backup.hasMD5
        let current = try scan(backup.contentURL, previous: [:], md5: useMD5)
        var byPath: [String: FileEntry] = [:]
        for entry in current { byPath[entry.path] = entry }

        var problems: [String] = []
        for expected in backup.marker.files {
            guard let found = byPath.removeValue(forKey: expected.path) else {
                problems.append("Missing: \(expected.path)")
                continue
            }
            if found.size != expected.size || found.sha256 != expected.sha256 {
                problems.append("Changed: \(expected.path)")
            } else if let a = expected.md5, let b = found.md5, a != b {
                problems.append("MD5 mismatch: \(expected.path)")
            }
        }
        for extra in byPath.keys.sorted() {
            problems.append("Unexpected file: \(extra)")
        }
        Log.write("Verified \(backup.name): \(problems.isEmpty ? "OK" : "\(problems.count) problem(s)")")
        return VerifyReport(fileCount: backup.marker.files.count, usedMD5: useMD5, problems: problems)
    }

    // MARK: Restore

    /// Copies a backup into `folder` as a new library folder that Resolve can connect to.
    /// Never overwrites anything.
    ///
    /// If the backed-up folder was "Resolve Projects" itself (one level too deep), the copy is
    /// wrapped in a new library folder, so the result is always:
    ///   <Library> (restored <date>)/Resolve Projects/...
    func restore(_ backup: BackupInfo, into folder: URL) throws -> URL {
        let source = URL(fileURLWithPath: backup.marker.sourcePath)
        let backedUpProjectsFolderOnly = source.lastPathComponent == LibraryShape.projectsFolder
        var libraryName = backedUpProjectsFolderOnly
            ? source.deletingLastPathComponent().lastPathComponent
            : source.lastPathComponent
        if libraryName.isEmpty || libraryName == "/" { libraryName = "Resolve Library" }
        if let libraryPath = backup.marker.libraryPath {
            libraryName = URL(fileURLWithPath: libraryPath).lastPathComponent
        }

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
        let copyRoot: URL
        if let libraryPath = backup.marker.libraryPath {
            // Format 2: the library folder is already inside the backup, complete.
            copyRoot = target
            try fm.copyItem(at: backup.url.appendingPathComponent(libraryPath), to: target)
        } else if backedUpProjectsFolderOnly {
            Log.write("This backup holds only the Resolve Projects folder. Wrapping it in a library folder.")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            copyRoot = target.appendingPathComponent(LibraryShape.projectsFolder)
            do {
                try fm.copyItem(at: backup.url, to: copyRoot)
            } catch {
                try? fm.removeItem(at: target)
                throw error
            }
        } else {
            copyRoot = target
            try fm.copyItem(at: backup.url, to: target)
        }
        try? fm.removeItem(at: copyRoot.appendingPathComponent(Self.markerName))
        try? fm.removeItem(at: copyRoot.appendingPathComponent(Self.checksumName))

        switch LibraryShape.check(target.path) {
        case .library:
            Log.write("Restore finished. Library layout OK (contains Resolve Projects).")
        default:
            Log.write("Restore finished, but the restored folder has no Resolve Projects folder inside. The backed-up folder may not have been a Resolve library.")
        }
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

    /// Lists every file with size, date and SHA-256 (plus MD5 if asked). Reuses the previous
    /// hashes when size and date are unchanged, so routine checks are fast.
    func scan(_ root: URL, previous: [String: FileEntry], md5: Bool) throws -> [FileEntry] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                             options: [.producesRelativePathURLs], errorHandler: nil) else {
            throw BackupError.unreadable(root.path)
        }
        var result: [FileEntry] = []
        for case let url as URL in enumerator {
            let relative = url.relativePath
            if url.lastPathComponent == ".DS_Store" || relative == Self.markerName || relative == Self.checksumName {
                continue
            }
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { continue }

            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0

            let sha: String
            let md5Value: String?
            if let prev = previous[relative], prev.size == size, prev.modified == modified,
               !md5 || prev.md5 != nil {
                sha = prev.sha256
                md5Value = md5 ? prev.md5 : nil
            } else {
                let hashes = try Self.hashes(of: url, md5: md5)
                sha = hashes.sha256
                md5Value = hashes.md5
            }
            result.append(FileEntry(path: relative, size: size, modified: modified, sha256: sha, md5: md5Value))
        }
        return result.sorted { $0.path < $1.path }
    }

    /// Same files with the same contents (dates ignored). MD5 is compared when both sides have it.
    static func sameContent(_ a: [FileEntry], _ b: [FileEntry]) -> Bool {
        guard a.count == b.count else { return false }
        let sa = a.sorted { $0.path < $1.path }
        let sb = b.sorted { $0.path < $1.path }
        for (x, y) in zip(sa, sb) {
            if x.path != y.path || x.size != y.size || x.sha256 != y.sha256 { return false }
            if let m1 = x.md5, let m2 = y.md5, m1 != m2 { return false }
        }
        return true
    }

    /// Reads the file once and feeds both hashers.
    static func hashes(of url: URL, md5: Bool) throws -> (sha256: String, md5: String?) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256()
        var md = Insecure.MD5()
        while true {
            let chunk: Data = try autoreleasepool {
                try handle.read(upToCount: 4 * 1024 * 1024) ?? Data()
            }
            if chunk.isEmpty { break }
            sha.update(data: chunk)
            if md5 { md.update(data: chunk) }
        }
        let shaHex = sha.finalize().map { String(format: "%02x", $0) }.joined()
        let mdHex = md5 ? md.finalize().map { String(format: "%02x", $0) }.joined() : nil
        return (shaHex, mdHex)
    }

    /// Where the library goes inside a backup folder. If Salai was pointed at the
    /// "Resolve Projects" folder itself, a library folder is added around it.
    static func snapshotLayout(for source: URL) -> (libraryPath: String, contentPath: String) {
        if source.lastPathComponent == LibraryShape.projectsFolder {
            var parent = source.deletingLastPathComponent().lastPathComponent
            if parent.isEmpty || parent == "/" { parent = "Resolve Library" }
            return (parent, parent + "/" + LibraryShape.projectsFolder)
        }
        return (source.lastPathComponent, source.lastPathComponent)
    }

    /// Standard md5sum format ("<hash>  <path>"), so it can be checked with other tools:
    ///   cd <backup folder> && md5sum -c checksums.md5
    static func checksumFileText(_ entries: [FileEntry], prefix: String) -> String {
        var text = ""
        for entry in entries {
            if let m = entry.md5 { text += "\(m)  \(prefix)/\(entry.path)\n" }
        }
        return text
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
