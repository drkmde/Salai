import AppKit

/// Simple append-only log at ~/Library/Logs/Salai.log
enum Log {
    static let url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Salai.log")

    private static let queue = DispatchQueue(label: "salai.log")

    static func write(_ message: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(formatter.string(from: Date()))  \(message)\n"
        let fileURL = url
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: fileURL)
            }
        }
    }
}

/// Detects DaVinci Resolve (free or Studio).
enum ResolveDetector {
    static func isResolve(_ app: NSRunningApplication) -> Bool {
        // Only count the real app window, not background helpers/daemons.
        guard app.activationPolicy == .regular else { return false }
        if let id = app.bundleIdentifier?.lowercased(),
           id.hasPrefix("com.blackmagic-design.davinciresolve") {
            return true
        }
        if let name = app.localizedName, name.hasPrefix("DaVinci Resolve") {
            return true
        }
        return false
    }

    static func isRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { !$0.isTerminated && isResolve($0) }
    }
}

/// Path helpers.
enum PathCheck {
    /// Rough check for folders that a cloud client syncs.
    static func looksLikeCloud(_ path: String) -> Bool {
        let p = path.lowercased()
        let markers = ["/library/cloudstorage/", "/library/mobile documents/", "/dropbox",
                       "/google drive", "/googledrive", "/onedrive", "/box sync", "/icloud"]
        return markers.contains { p.contains($0) }
    }

    static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// True if `child` is `parent` or inside it.
    static func isInside(_ child: String, _ parent: String) -> Bool {
        let c = normalized(child) + "/"
        let p = normalized(parent) + "/"
        return c.hasPrefix(p)
    }
}

/// Recognises the on-disk layout of a DaVinci Resolve project library:
///   <Library folder>/Resolve Projects/Users/<user>/Projects/<project>/Project.db
/// Resolve connects to the library folder: the one that CONTAINS "Resolve Projects".
enum LibraryShape {
    static let projectsFolder = "Resolve Projects"

    enum Kind {
        case library               // contains "Resolve Projects": correct
        case projectsFolderItself  // is "Resolve Projects": one level too deep
        case unknown               // exists, but doesn't look like a library
        case missing
    }

    static func check(_ path: String) -> Kind {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return .missing }
        let url = URL(fileURLWithPath: path)
        if url.lastPathComponent == projectsFolder { return .projectsFolderItself }
        isDir = false
        if fm.fileExists(atPath: url.appendingPathComponent(projectsFolder).path, isDirectory: &isDir), isDir.boolValue {
            return .library
        }
        return .unknown
    }
}
