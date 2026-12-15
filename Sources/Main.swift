import AppKit

@main
struct SalaiMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let controller = AppController()
        app.delegate = controller
        app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        withExtendedLifetime(controller) {
            app.run()
        }
    }
}
