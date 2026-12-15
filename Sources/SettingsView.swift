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
                      subtitle: "The local folder your project library lives in.",
                      path: settings.sourcePath,
                      panelMessage: "Choose your DaVinci Resolve library folder") { settings.sourcePath = $0 }

            folderRow(title: "Back up to",
                      subtitle: "Usually a folder in Dropbox, Google Drive, iCloud Drive, etc.",
                      path: settings.destinationPath,
                      panelMessage: "Choose where backups should go") { settings.destinationPath = $0 }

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
