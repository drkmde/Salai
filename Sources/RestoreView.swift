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
                    self.message = "Restored to: \(url.path)"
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
            Text("Pick a backup, then choose a local folder to copy it into. Your current library and your backups are not changed.")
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

            Text("To use a restored library, open the Project Manager in DaVinci Resolve, add a project library, and point it at the restored folder.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Restore To…") { model.restoreSelected() }
                    .disabled(model.selected == nil || model.busy)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
