import Foundation

struct BackupConfig {
    let source: URL
    let destination: URL
    let keepCount: Int
    let useMD5: Bool
}

enum NotifyMode: String, CaseIterable, Identifiable {
    case failuresOnly, all, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .failuresOnly: return "Only when something goes wrong"
        case .all: return "Every backup"
        case .none: return "Never"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    @Published var sourcePath: String { didSet { defaults.set(sourcePath, forKey: "sourcePath") } }
    @Published var destinationPath: String { didSet { defaults.set(destinationPath, forKey: "destinationPath") } }
    @Published var keepCount: Int { didSet { defaults.set(keepCount, forKey: "keepCount") } }
    @Published var notifyMode: NotifyMode { didSet { defaults.set(notifyMode.rawValue, forKey: "notifyMode") } }
    @Published var paused: Bool { didSet { defaults.set(paused, forKey: "paused") } }
    @Published var useMD5: Bool { didSet { defaults.set(useMD5, forKey: "useMD5") } }

    private init() {
        Self.migrateFromOldName(into: defaults)
        sourcePath = defaults.string(forKey: "sourcePath") ?? ""
        destinationPath = defaults.string(forKey: "destinationPath") ?? ""
        let keep = defaults.integer(forKey: "keepCount")
        keepCount = keep > 0 ? keep : 20
        notifyMode = NotifyMode(rawValue: defaults.string(forKey: "notifyMode") ?? "") ?? .failuresOnly
        paused = defaults.bool(forKey: "paused")
        useMD5 = defaults.bool(forKey: "useMD5")   // off unless switched on
    }

    /// One-time copy of settings from the earlier "ResolveBackup" build.
    private static func migrateFromOldName(into defaults: UserDefaults) {
        guard defaults.string(forKey: "sourcePath") == nil,
              let old = UserDefaults(suiteName: "com.local.resolvebackup"),
              old.string(forKey: "sourcePath") != nil else { return }
        for key in ["sourcePath", "destinationPath", "keepCount", "notifyMode", "paused", "lastBackupAt"] {
            if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
        }
        Log.write("Settings copied from the old ResolveBackup build")
    }

    var lastBackupAt: Date? {
        get { defaults.object(forKey: "lastBackupAt") as? Date }
        set { defaults.set(newValue, forKey: "lastBackupAt") }
    }

    var config: BackupConfig? {
        guard !sourcePath.isEmpty, !destinationPath.isEmpty else { return nil }
        return BackupConfig(
            source: URL(fileURLWithPath: sourcePath, isDirectory: true),
            destination: URL(fileURLWithPath: destinationPath, isDirectory: true),
            keepCount: max(1, keepCount),
            useMD5: useMD5
        )
    }
}
