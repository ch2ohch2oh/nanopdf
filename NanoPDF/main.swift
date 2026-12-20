import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    // The first one made becomes the shared one.
    _ = DocumentController()
    let delegate = AppDelegate()
    app.delegate = delegate
    app.mainMenu = MainMenu.build()
    withExtendedLifetime(delegate) { app.run() }
}
