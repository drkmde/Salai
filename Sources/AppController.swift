import AppKit
import SwiftUI
import UserNotifications

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    /// Wait after Resolve quits before backing up, so everything is flushed to disk.
    static let graceSeconds: TimeInterval = 30

    private var settings: AppSettings { AppSettings.shared }
    private let engine = BackupEngine()
    private let workQueue = DispatchQueue(label: "salai.work", qos: .utility)

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()

    private var resolveRunning = false
    private var isBackingUp = false
    private var pendingGeneration = 0
    private var pendingFireDate: Date?
    private var lastCheckAt: Date?
    private var lastMessage: String?
    private var lastError: String?

    private var settingsWindow: NSWindow?
    private var restoreWindow: NSWindow?

    // MARK: Startup

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appLaunched(_:)),
                       name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appTerminated(_:)),
                       name: NSWorkspace.didTerminateApplicationNotification, object: nil)

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        resolveRunning = ResolveDetector.isRunning()
        Log.write("App started. Resolve open: \(resolveRunning)")
        updateIcon()

        if settings.config == nil {
            showSettings()
        } else if !resolveRunning {
            // Catch-up check: covers Resolve having been closed while this app wasn't running.
            scheduleAutomaticBackup(after: 10, reason: "app started")
        }
    }

    // MARK: Resolve open / close

    @objc private func appLaunched(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              ResolveDetector.isResolve(app) else { return }
        Log.write("Resolve opened (\(app.bundleIdentifier ?? "unknown id"))")
        resolveRunning = true
        cancelPending()
        updateIcon()
    }

    @objc private func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              ResolveDetector.isResolve(app) else { return }
        Log.write("Resolve closed")
        resolveRunning = ResolveDetector.isRunning()
        if !resolveRunning {
            scheduleAutomaticBackup(after: Self.graceSeconds, reason: "Resolve closed")
        }
        updateIcon()
    }

    // MARK: Scheduling

    private func scheduleAutomaticBackup(after seconds: TimeInterval, reason: String) {
        pendingGeneration += 1
        let generation = pendingGeneration
        pendingFireDate = Date().addingTimeInterval(seconds)
        Log.write("Backup check scheduled in \(Int(seconds))s (\(reason))")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self = self, self.pendingGeneration == generation else { return }
            self.pendingFireDate = nil
            if self.settings.paused {
                Log.write("Automatic backup skipped: paused")
                self.updateIcon()
                return
            }
            self.startBackup(force: false, manual: false)
        }
        updateIcon()
    }

    private func cancelPending() {
        pendingGeneration += 1
        pendingFireDate = nil
    }

    // MARK: Backup

    private func startBackup(force: Bool, manual: Bool) {
        guard !isBackingUp else { return }
        guard let cfg = settings.config else {
            if manual { showSettings() }
            return
        }

        resolveRunning = ResolveDetector.isRunning()
        if resolveRunning {
            if manual {
                showAlert("DaVinci Resolve is open",
                          "Close Resolve first. Copying the library while Resolve is using it can produce a broken backup.")
            }
            updateIcon()
            return
        }

        cancelPending()
        isBackingUp = true
        updateIcon()
        Log.write(manual ? "Manual backup started" : "Automatic check started")

        let engine = self.engine
        workQueue.async {
            let result = Result<BackupOutcome, Error>(catching: {
                try engine.run(cfg, force: force, resolveRunning: { ResolveDetector.isRunning() })
            })
            DispatchQueue.main.async { [weak self] in
                self?.finishBackup(result, manual: manual)
            }
        }
    }

    private func finishBackup(_ result: Result<BackupOutcome, Error>, manual: Bool) {
        isBackingUp = false
        lastCheckAt = Date()

        switch result {
        case .success(.created(let info, let deleted)):
            settings.lastBackupAt = info.marker.createdAt
            lastError = nil
            lastMessage = deleted > 0 ? "Removed \(deleted) old backup(s)" : nil
            if settings.notifyMode == .all {
                notify("Backup complete", info.name)
            }
        case .success(.noChanges):
            lastError = nil
            lastMessage = "Up to date. Nothing has changed."
        case .success(.skippedResolveOpen):
            lastMessage = "Skipped: Resolve was opened"
            Log.write("Backup skipped: Resolve open")
        case .failure(let error):
            let text = error.localizedDescription
            lastError = text
            lastMessage = nil
            Log.write("Backup FAILED: \(text)")
            if settings.notifyMode != .none {
                notify("Backup failed", text)
            }
            if manual {
                showAlert("Backup failed", text)
            }
        }
        updateIcon()
    }

    // MARK: Menu

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        for line in statusLines() {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let configured = settings.config != nil
        let backupTitle = resolveRunning ? "Back Up Now (close Resolve first)" : "Back Up Now"
        addItem(backupTitle, #selector(backUpNow), key: "b",
                enabled: configured && !resolveRunning && !isBackingUp)
        addItem("Restore a Backup…", #selector(openRestore), enabled: configured)
        addItem("Open Backup Folder", #selector(openBackupFolder), enabled: configured)
        menu.addItem(.separator())

        let pause = addItem("Pause Automatic Backups", #selector(togglePause))
        pause.state = settings.paused ? .on : .off
        addItem("Settings…", #selector(openSettings), key: ",")
        addItem("View Log", #selector(viewLog))
        menu.addItem(.separator())
        addItem("Quit", #selector(quit), key: "q")
    }

    @discardableResult
    private func addItem(_ title: String, _ action: Selector, key: String = "", enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    private func statusLines() -> [String] {
        guard settings.config != nil else { return ["Not set up yet. Open Settings."] }
        var lines: [String] = []

        if isBackingUp {
            lines.append("Backing up…")
        } else if resolveRunning {
            lines.append("Resolve is open. Backups paused.")
        } else if let fire = pendingFireDate {
            lines.append("Backing up in \(max(0, Int(fire.timeIntervalSinceNow)))s…")
        } else if settings.paused {
            lines.append("Automatic backups paused")
        }

        if let error = lastError {
            let short = error.count > 70 ? String(error.prefix(70)) + "…" : error
            lines.append("⚠︎ Last attempt failed: \(short)")
        }

        if let last = settings.lastBackupAt {
            lines.append("Last backup: \(friendly(last))")
        } else {
            lines.append("No backups yet")
        }

        if let message = lastMessage, lastError == nil {
            lines.append(message)
        }
        return lines
    }

    private func friendly(_ date: Date) -> String {
        let absolute = DateFormatter()
        absolute.dateStyle = .medium
        absolute.timeStyle = .short
        absolute.doesRelativeDateFormatting = true
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .short
        return "\(absolute.string(from: date)) (\(relative.localizedString(for: date, relativeTo: Date())))"
    }

    /// The icon is always two overlapping squares (a copy of a copy).
    /// State shows as: dashed while copying, greyed while paused, "!" / "?" beside it for problems.
    private func updateIcon() {
        var symbol = "square.on.square"
        var badge = ""
        var dimmed = false
        let tooltip: String
        if settings.config == nil {
            badge = "?"; tooltip = "Salai: not set up"
        } else if isBackingUp {
            symbol = "square.on.square.dashed"; tooltip = "Salai: backing up…"
        } else if lastError != nil {
            badge = "!"; tooltip = "Salai: last backup failed"
        } else if resolveRunning {
            dimmed = true; tooltip = "Salai: Resolve is open, backups paused"
        } else if settings.paused {
            dimmed = true; tooltip = "Salai: automatic backups paused"
        } else if pendingFireDate != nil {
            tooltip = "Salai: backup starting soon"
        } else {
            tooltip = "Salai: up to date"
        }

        guard let button = statusItem?.button else { return }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
            ?? NSImage(systemSymbolName: "square.on.square", accessibilityDescription: tooltip)
        if let image = image {
            image.isTemplate = true
            button.image = image
            button.imagePosition = badge.isEmpty ? .imageOnly : .imageLeading
            button.title = badge
        } else {
            button.image = nil
            button.title = "S" + badge
        }
        button.appearsDisabled = dimmed
        button.toolTip = tooltip
    }

    // MARK: Menu actions

    @objc private func backUpNow() {
        startBackup(force: true, manual: true)
    }

    @objc private func togglePause() {
        settings.paused.toggle()
        Log.write(settings.paused ? "Automatic backups paused" : "Automatic backups resumed")
        if !settings.paused && !resolveRunning {
            scheduleAutomaticBackup(after: 5, reason: "resumed")
        }
        updateIcon()
    }

    @objc private func openBackupFolder() {
        guard let cfg = settings.config else { return }
        NSWorkspace.shared.open(cfg.destination)
    }

    @objc private func viewLog() {
        if !FileManager.default.fileExists(atPath: Log.url.path) {
            Log.write("Log created")
        }
        NSWorkspace.shared.open(Log.url)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    @objc private func openSettings() {
        showSettings()
    }

    private func showSettings() {
        if settingsWindow == nil {
            let window = makeWindow(title: "Salai Settings", view: SettingsView(settings: settings))
            window.delegate = self
            settingsWindow = window
        }
        present(settingsWindow!)
    }

    @objc private func openRestore() {
        guard let cfg = settings.config else { showSettings(); return }
        restoreWindow?.close()
        let model = RestoreModel(engine: engine, destination: cfg.destination)
        let window = makeWindow(title: "Restore a Backup", view: RestoreView(model: model))
        restoreWindow = window
        present(window)
        model.load()
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === settingsWindow else { return }
        updateIcon()
        // After setup or changes, run a check (it does nothing if nothing changed).
        if settings.config != nil && !resolveRunning && !isBackingUp {
            scheduleAutomaticBackup(after: 3, reason: "settings closed")
        }
    }

    // MARK: Helpers

    private func makeWindow<V: View>(title: String, view: V) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    private func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func showAlert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
