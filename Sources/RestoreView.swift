import SwiftUI
import AppKit

@MainActor
final class RestoreModel: ObservableObject {
    let engine: BackupEngine
    let destination: URL

    @Published var backups: [BackupInfo] = []
    @Published var selectedID: String?
    @Published var loading = true
    @Published var busy = false
    @Published var message: String?

    init(engine: BackupEngine, destination: URL) {
        self.engine = engine
        self.destination = destination
    }

    var selected: BackupInfo? {
        backups.first { $0.id == selectedID }
    }

    func load() {
        loading = true
        let engine = self.engine
        let dest = self.destination
        DispatchQueue.global(qos: .userInitiated).async {
            let list = engine.listBackups(in: dest)
            DispatchQueue.main.async {
                self.backups = list
                self.selectedID = list.first?.id
                self.loading = false
            }
        }
    }

    func verifySelected() {
        guard let backup = selected else { return }
        busy = true
        message = "Verifying \(backup.name)…"
        let engine = self.engine
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<VerifyReport, Error>(catching: { try engine.verify(backup) })
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let report):
                    let method = report.usedMD5 ? "SHA-256 + MD5" : "SHA-256"
                    if report.ok {
                        self.message = "✓ \(backup.name): all \(report.fileCount) files match (\(method))."
                    } else {
                        let shown = report.problems.prefix(6).joined(separator: "\n")
                        let more = report.problems.count > 6 ? "\n…and \(report.problems.count - 6) more (see log)" : ""
                        self.message = "⚠︎ \(backup.name): \(report.problems.count) problem(s)\n\(shown)\(more)"
                        for problem in report.problems { Log.write("  \(problem)") }
                    }
                case .failure(let error):
                    self.message = "Couldn't verify: \(error.localizedDescription)"
                }
            }
        }
    }

    func restoreSelected() {
        guard let backup = selected else { return }
        guard let folder = FolderPicker.pick(
            message: "Choose a LOCAL folder to restore into (not your cloud backup folder).",
            prompt: "Restore Here") else { return }

        if PathCheck.isInside(folder.path, destination.path) {
            message = "Pick a folder outside the backup folder. Restoring into it would mix a working library in with your backups."
            return
        }
        if PathCheck.looksLikeCloud(folder.path) {
            let alert = NSAlert()
            alert.messageText = "That folder looks cloud-synced"
            alert.informativeText = "If Resolve uses a library inside a cloud folder you'll get sync errors again. Restore there anyway?"
            alert.addButton(withTitle: "Choose Another Folder")
            alert.addButton(withTitle: "Restore Anyway")
            if alert.runModal() == .alertFirstButtonReturn { return }
        }

        busy = true
        message = "Restoring \(backup.name)…"
        let engine = self.engine
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<URL, Error>(catching: { try engine.restore(backup, into: folder) })
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let url):
                    if case .library = LibraryShape.check(url.path) {
                        self.message = "Restored to: \(url.path)\n\nIn Resolve, connect a project library and choose the \"\(url.lastPathComponent)\" folder (the one containing Resolve Projects)."
                    } else {
                        self.message = "Restored to: \(url.path)\n\n⚠︎ It has no \"Resolve Projects\" folder inside, so Resolve may not recognise it. The backed-up folder may not have been a Resolve library."
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                case .failure(let error):
                    self.message = "Restore failed: \(error.localizedDescription)"
                    Log.write("Restore FAILED: \(error.localizedDescription)")
                }
            }
        }
    }
}

struct RestoreView: View {
    @ObservedObject var model: RestoreModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pick a backup, then choose a local folder to copy it into. Your current library and your backups are not changed. Verify re-checks a backup against the checksums recorded when it was made.")
                .fixedSize(horizontal: false, vertical: true)

            if model.loading {
                ProgressView("Loading backups…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else if model.backups.isEmpty {
                Text("No backups found in the backup folder yet.")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List(model.backups, selection: $model.selectedID) { backup in
                    HStack {
                        Text(backup.name).font(.system(.body, design: .monospaced))
                        if backup.hasMD5 {
                            Text("MD5")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: backup.marker.totalBytes, countStyle: .file))
                            .foregroundColor(.secondary)
                    }
                }
                .frame(height: 260)
            }

            if let message = model.message {
                Text(message)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("To use a restored library: in DaVinci Resolve's Project Manager, add/connect a project library and choose the restored folder, the one that contains \"Resolve Projects\" (not \"Resolve Projects\" itself).")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Verify") { model.verifySelected() }
                    .disabled(model.selected == nil || model.busy)
                    .help("Re-read every file in this backup and check it against the checksums recorded when it was made")
                Button("Restore To…") { model.restoreSelected() }
                    .disabled(model.selected == nil || model.busy)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
