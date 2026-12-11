import AppKit
import SlipCore

@main
struct SlipMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let coordinator = AppCoordinator()
        app.delegate = coordinator
        withExtendedLifetime(coordinator) {
            app.run()
        }
    }
}
