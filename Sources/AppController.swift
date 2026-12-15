import AppKit
import SwiftUI
import UserNotifications

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    /// Wait after Resolve quits before backing up, so everything is flushed to disk.
    static let graceSeconds: TimeInterval = 30

    private var settings: AppSettings { AppSettings.shared }
    private let state = AppState()
    private let engine = BackupEngine()
    private let workQueue = DispatchQueue(label: "salai.work", qos: .utility)

    private var statusItem: NSStatusItem!
    private var icon: IconAnimator!
    private var panel: MenuPanelController!

    private var pendingGeneration = 0

    private var settingsWindow: NSWindow?
    private var restoreWindow: NSWindow?

    // MARK: Startup

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            icon = IconAnimator(button: button)
        }

        panel = MenuPanelController(content: PanelView(state: state, settings: settings, actions: makeActions()),
                                    observing: [state.objectWillChange, settings.objectWillChange])

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appLaunched(_:)),
                       name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appTerminated(_:)),
                       name: NSWorkspace.didTerminateApplicationNotification, object: nil)

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        state.lastBackupAt = settings.lastBackupAt
        state.configured = settings.config != nil
        state.resolveRunning = ResolveDetector.isRunning()
        Log.write("App started (v1.1.1). Resolve open: \(state.resolveRunning)")
        updateIcon()

        if settings.config == nil {
            showSettings()
        } else if !state.resolveRunning {
            // Catch-up check: covers Resolve having been closed while this app wasn't running.
            scheduleAutomaticBackup(after: 10, afterResolve: false, reason: "app started")
        }
    }

    private func makeActions() -> PanelActions {
        PanelActions(
            backUpNow: { [weak self] in self?.backUpNow() },
            startNow: { [weak self] in self?.skipTimer() },
            setAutomatic: { [weak self] on in self?.setAutomatic(on) },
            restore: { [weak self] in self?.openRestore() },
            openFolder: { [weak self] in self?.openBackupFolder() },
            settings: { [weak self] in self?.showSettings() },
            log: { [weak self] in self?.viewLog() },
            quit: { NSApp.terminate(nil) }
        )
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        panel.toggle(from: sender)
    }

    // MARK: Resolve open / close

    @objc private func appLaunched(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              ResolveDetector.isResolve(app) else { return }
        Log.write("Resolve opened (\(app.bundleIdentifier ?? "unknown id"))")
        state.resolveRunning = true
        cancelPending()
        updateIcon()
    }

    @objc private func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              ResolveDetector.isResolve(app) else { return }
        Log.write("Resolve closed")
        state.resolveRunning = ResolveDetector.isRunning()
        if !state.resolveRunning {
            scheduleAutomaticBackup(after: Self.graceSeconds, afterResolve: true, reason: "Resolve closed")
        }
        updateIcon()
    }

    // MARK: Scheduling

    private func scheduleAutomaticBackup(after seconds: TimeInterval, afterResolve: Bool, reason: String) {
        pendingGeneration += 1
        let generation = pendingGeneration
        state.pendingDuration = seconds
        state.pendingAfterResolve = afterResolve
        state.pendingFireDate = Date().addingTimeInterval(seconds)
        Log.write("Backup check scheduled in \(Int(seconds))s (\(reason))")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self = self, self.pendingGeneration == generation else { return }
            self.state.pendingFireDate = nil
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
        state.pendingFireDate = nil
    }

    /// "Skip Timer, Start Now": does exactly what the timer would have done, just now.
    private func skipTimer() {
        guard state.pendingFireDate != nil else { return }
        Log.write("Timer skipped")
        cancelPending()
        startBackup(force: false, manual: true)
    }

    // MARK: Backup

    private func backUpNow() {
        startBackup(force: true, manual: true)
    }

    private func startBackup(force: Bool, manual: Bool) {
        guard !state.isBackingUp else { return }
        guard let cfg = settings.config else {
            if manual { showSettings() }
            return
        }

        state.resolveRunning = ResolveDetector.isRunning()
        if state.resolveRunning {
            if manual {
                panel.hide()
                showAlert("DaVinci Resolve is open",
                          "Quit Resolve first. Copying the library while Resolve is using it can produce a broken backup.")
            }
            updateIcon()
            return
        }

        cancelPending()
        state.isBackingUp = true
        state.phase = .checking
        icon.setWorking(true)
        updateIcon()
        Log.write(force ? "Manual backup started" : "Backup check started")

        let engine = self.engine
        let state = self.state
        workQueue.async {
            let result = Result<BackupOutcome, Error>(catching: {
                try engine.run(cfg, force: force,
                               resolveRunning: { ResolveDetector.isRunning() },
                               phase: { phase in
                                   DispatchQueue.main.async { state.phase = phase }
                               })
            })
            DispatchQueue.main.async { [weak self] in
                self?.finishBackup(result, manual: manual)
            }
        }
    }

    private func finishBackup(_ result: Result<BackupOutcome, Error>, manual: Bool) {
        state.isBackingUp = false
        state.phase = nil

        switch result {
        case .success(.created(let info, let deleted)):
            settings.lastBackupAt = info.marker.createdAt
            state.lastBackupAt = info.marker.createdAt
            state.lastError = nil
            state.lastMessage = deleted > 0 ? "Saved \(info.name), removed \(deleted) old" : "Saved \(info.name)"
            icon.finish(success: true)
            if settings.notifyMode == .all {
                notify("Backup complete", info.name)
            }
        case .success(.noChanges):
            state.lastError = nil
            state.lastMessage = "Checked just now. Nothing has changed."
            icon.finish(success: true)
        case .success(.skippedResolveOpen):
            state.lastMessage = "Skipped: Resolve was opened"
            Log.write("Backup skipped: Resolve open")
            icon.setWorking(false)
        case .failure(let error):
            let text = error.localizedDescription
            state.lastError = text
            state.lastMessage = nil
            Log.write("Backup FAILED: \(text)")
            icon.finish(success: false)
            if settings.notifyMode != .none {
                notify("Backup failed", text)
            }
            if manual {
                panel.hide()
                showAlert("Backup failed", text)
            }
        }
        updateIcon()
    }

    // MARK: Icon

    private func updateIcon() {
        state.configured = settings.config != nil

        let tooltip: String
        let base: IconAnimator.Base
        if !state.configured {
            base = .badge("?"); tooltip = "Salai: not set up"
        } else if state.isBackingUp {
            base = .normal; tooltip = "Salai: backing up…"
        } else if state.lastError != nil {
            base = .badge("!"); tooltip = "Salai: last backup failed"
        } else if state.resolveRunning {
            base = .dimmed; tooltip = "Salai: Resolve is open, backups paused"
        } else if settings.paused {
            base = .dimmed; tooltip = "Salai: automatic backups off"
        } else if state.pendingFireDate != nil {
            base = .normal; tooltip = "Salai: backup starting soon"
        } else {
            base = .normal; tooltip = "Salai: up to date"
        }
        icon?.setBase(base)
        statusItem.button?.toolTip = tooltip
    }

    // MARK: Actions

    private func setAutomatic(_ on: Bool) {
        settings.paused = !on
        Log.write(on ? "Automatic backups on" : "Automatic backups off")
        if on && !state.resolveRunning && !state.isBackingUp {
            scheduleAutomaticBackup(after: 5, afterResolve: false, reason: "automatic backups switched on")
        }
        updateIcon()
    }

    private func openBackupFolder() {
        guard let cfg = settings.config else { return }
        panel.hide()
        NSWorkspace.shared.open(cfg.destination)
    }

    private func viewLog() {
        panel.hide()
        if !FileManager.default.fileExists(atPath: Log.url.path) {
            Log.write("Log created")
        }
        NSWorkspace.shared.open(Log.url)
    }

    private func showSettings() {
        panel?.hide()
        if settingsWindow == nil {
            let window = makeWindow(title: "Salai Settings", view: SettingsView(settings: settings))
            window.delegate = self
            settingsWindow = window
        }
        present(settingsWindow!)
    }

    private func openRestore() {
        guard let cfg = settings.config else { showSettings(); return }
        panel.hide()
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
        if settings.config != nil && !state.resolveRunning && !state.isBackingUp {
            scheduleAutomaticBackup(after: 3, afterResolve: false, reason: "settings closed")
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
