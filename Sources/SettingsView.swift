import SwiftUI
import AppKit
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            folderRow(title: "DaVinci Resolve library",
                      subtitle: "The folder that contains \"Resolve Projects\". In Resolve: Project Manager → right-click the library → Reveal in Finder.",
                      path: settings.sourcePath,
                      panelMessage: "Choose your DaVinci Resolve library folder (the one that contains \"Resolve Projects\")") { picked in
                settings.sourcePath = Self.libraryFolder(for: picked)
            }

            folderRow(title: "Back up to",
                      subtitle: "Usually a folder in Dropbox, Google Drive, iCloud Drive, etc.",
                      path: settings.destinationPath,
                      panelMessage: "Choose where backups should go") { settings.destinationPath = $0 }

            libraryStatus

            ForEach(warnings, id: \.self) { warning in
                Text("⚠︎ " + warning)
                    .font(.callout)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Stepper("Keep the last \(settings.keepCount) backups", value: $settings.keepCount, in: 1...200)

            VStack(alignment: .leading, spacing: 4) {
                Toggle("MD5 checksums", isOn: $settings.useMD5)
                    .toggleStyle(.switch)
                Text("Every backup is always verified file-by-file with SHA-256. Switching this on also checks each file with MD5 and writes a standard checksums.md5 file into each backup, which other tools (md5sum, DIT offload software) can check later. It takes slightly longer.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Picker("Notify me", selection: $settings.notifyMode) {
                ForEach(NotifyMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 360)

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Open at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                if let loginError = loginError {
                    Text("Couldn't change this: \(loginError). Move the app to the Applications folder and try again.")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            Text("Backups run automatically about 30 seconds after you quit DaVinci Resolve, and when this app starts. If nothing in the library has changed, no new backup is made. Back Up Now always makes one.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 520)
    }

    /// If someone picks the "Resolve Projects" folder itself, use the library folder above it.
    static func libraryFolder(for path: String) -> String {
        let url = URL(fileURLWithPath: path)
        if url.lastPathComponent == LibraryShape.projectsFolder {
            return url.deletingLastPathComponent().path
        }
        return path
    }

    @ViewBuilder
    private var libraryStatus: some View {
        if !settings.sourcePath.isEmpty {
            switch LibraryShape.check(settings.sourcePath) {
            case .library:
                Text("✓ Looks like a Resolve project library (contains \"Resolve Projects\").")
                    .font(.callout)
                    .foregroundColor(.green)
            case .projectsFolderItself:
                VStack(alignment: .leading, spacing: 6) {
                    Text("⚠︎ This is the \"Resolve Projects\" folder itself. Resolve connects to the folder above it, so back that up instead. Backups made before this change can still be restored. Salai rebuilds the right layout when restoring.")
                        .font(.callout)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Use the library folder instead") {
                        settings.sourcePath = Self.libraryFolder(for: settings.sourcePath)
                    }
                }
            case .unknown:
                Text("⚠︎ There's no \"Resolve Projects\" folder inside this one, so it may not be a Resolve project library.")
                    .font(.callout)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .missing:
                Text("⚠︎ This folder can't be found.")
                    .font(.callout)
                    .foregroundColor(.orange)
            }
        }
    }

    private var warnings: [String] {
        var result: [String] = []
        let source = settings.sourcePath
        let dest = settings.destinationPath
        if !source.isEmpty && PathCheck.looksLikeCloud(source) {
            result.append("Your live library looks like it's inside a cloud-synced folder. Move it to a local folder (for example ~/Movies), or the sync errors will continue.")
        }
        if !source.isEmpty && !dest.isEmpty &&
            (PathCheck.isInside(dest, source) || PathCheck.isInside(source, dest)) {
            result.append("The backup folder can't be inside the library, or the other way round.")
        }
        if !dest.isEmpty && !PathCheck.looksLikeCloud(dest) {
            result.append("The backup folder doesn't look like a cloud folder. That works, but the backups won't be off-site.")
        }
        return result
    }

    private func folderRow(title: String, subtitle: String, path: String, panelMessage: String,
                           onPick: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(subtitle).font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(path.isEmpty ? "Not chosen" : path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(path.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Choose…") {
                    if let picked = FolderPicker.pick(message: panelMessage, prompt: "Choose") {
                        onPick(picked.path)
                    }
                }
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

@MainActor
enum FolderPicker {
    static func pick(message: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = prompt
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
