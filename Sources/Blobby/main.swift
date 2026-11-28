import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    let feeds = Feeds()
    var blob: BlobController!
    var engine: Engine!
    var bar: BarController!
    var status: NSStatusItem!

    func applicationDidFinishLaunching(_ note: Notification) {
        blob = BlobController()
        engine = Engine(store: store, blob: blob)
        bar = BarController(store: store, feeds: feeds, actions: BarActions(
            start: { [weak self] goal, end in self?.engine.startSession(goal: goal, end: end) },
            end: { [weak self] in self?.engine.endSession() },
            extend: { [weak self] m in self?.engine.extend(minutes: m) }
        ))
        engine.onTimeUp = { [weak self] in self?.bar.expand() }
        engine.onNudgeTap = { [weak self] in self?.bar.ui.tab = .today; self?.bar.expand() }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "drop.fill", accessibilityDescription: "Blobby")
        let menu = NSMenu()
        menu.addItem(item("Lock in…", #selector(lockIn), "l"))
        menu.addItem(item("Show / hide goals bar", #selector(toggleBar), "b"))
        menu.addItem(item("Move bar back to the right", #selector(resetBar), ""))
        menu.addItem(.separator())
        menu.addItem(item("Quit Blobby", #selector(quit), "q"))
        status.menu = menu

        bar.show()
        engine.start()
        feeds.start()
        engine.nextUp = { [weak self] in
            guard let self else { return nil }
            return self.feeds.upNext(excluding: self.store.state.tasks).first?.todayText
        }
    }

    private func item(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc func lockIn() { bar.expand() }
    @objc func toggleBar() { bar.toggle() }
    @objc func resetBar() { bar.placeRight(); bar.show() }
    @objc func quit() { NSApp.terminate(nil) }
}

if CommandLine.arguments.contains("--selftest") {
    SelfTest.run()
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
