import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = Store()
    let feeds = Feeds()
    var blob: BlobController!
    var engine: Engine!
    var bar: BarController!
    var status: NSStatusItem!
    var hotKey: HotKey?
    var loginMenuItem: NSMenuItem!
    var cornerMenuItem: NSMenuItem!
    var tuckMenuItem: NSMenuItem!
    var themeItems: [Theme: NSMenuItem] = [:]

    func applicationDidFinishLaunching(_ note: Notification) {
        blob = BlobController()
        engine = Engine(store: store, blob: blob)
        bar = BarController(store: store, feeds: feeds, actions: BarActions(
            start: { [weak self] goal, end in self?.engine.startSession(goal: goal, end: end) },
            end: { [weak self] in self?.engine.endSession() },
            extend: { [weak self] m in self?.engine.extend(minutes: m) },
            pause: { [weak self] in self?.engine.pause() },
            resume: { [weak self] in self?.engine.resume() },
            cornerChanged: { [weak self] in self?.applyCorner() },
            startUntilDone: { [weak self] goal in self?.engine.startSession(goal: goal, end: nil, untilDone: true) },
            finish: { [weak self] in self?.engine.finish() },
            notYet: { [weak self] in self?.engine.notYet() }
        ))
        engine.onTimeUp = { [weak self] in self?.bar.expand() }
        engine.onNudgeTap = { [weak self] in self?.bar.ui.tab = .today; self?.bar.expand() }
        engine.onOpenStats = { [weak self] in self?.bar.ui.tab = .today; self?.bar.ui.showStats = true; self?.bar.expand() }
        engine.onMorning = { [weak self] in self?.bar.startMorning() }
        engine.courseTitles = { [weak self] in self?.feeds.courseTitles ?? [:] }
        engine.canvasDueTomorrow = { [weak self] in
            guard let self else { return [] }
            let cal = Calendar.current
            let end = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: Date()))!
            return self.feeds.upNext(excluding: self.store.state.tasks)
                .filter { !$0.overdue && ($0.date ?? .distantFuture) < end && $0.date.map { cal.isDateInTomorrow($0) } == true }
                .map(\.todayText)
        }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "drop.fill", accessibilityDescription: "Blobby")
        let menu = NSMenu()
        menu.addItem(item("Lock in…  (⌃⌥B)", #selector(lockIn), ""))
        menu.addItem(item("Show / hide Blobby", #selector(toggleBar), "b"))
        menu.addItem(item("Reset Blobby's position", #selector(resetBar), ""))
        tuckMenuItem = item("Shrink to a triangle", #selector(toggleTuck), "")
        menu.addItem(tuckMenuItem)
        menu.addItem(.separator())
        let themeMenu = NSMenu()
        for t in Theme.allCases {
            let i = item(t.title, #selector(pickTheme(_:)), "")
            i.representedObject = t.rawValue
            themeItems[t] = i
            themeMenu.addItem(i)
        }
        let themeRoot = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        themeRoot.submenu = themeMenu
        menu.addItem(themeRoot)
        cornerMenuItem = item("Keep Blobby in the corner while locked in", #selector(toggleCorner), "")
        menu.addItem(cornerMenuItem)
        loginMenuItem = item("Open at login", #selector(toggleLogin), "")
        menu.addItem(loginMenuItem)
        menu.addItem(item("Morning check-in now", #selector(morningNow), ""))
        menu.addItem(item("Night check-in now", #selector(nightNow), ""))
        menu.addItem(item("Set up phone silencing…", #selector(openShortcuts), ""))
        menu.addItem(.separator())
        menu.addItem(item("Quit Blobby", #selector(quit), "q"))
        menu.delegate = self
        status.menu = menu

        LoginItem.enableOnFirstRun()
        hotKey = HotKey.controlOptionB { [weak self] in self?.bar.hotKeyPressed() }
        FocusSync.checkInstalled { [weak self] ok in self?.store.focusShortcutsMissing = !ok }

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

    @objc func lockIn() { bar.hotKeyPressed() }
    @objc func nightNow() { engine.nightCheckIn(always: true) }
    @objc func morningNow() { engine.startMorning(); bar.panel.makeKey() }
    @objc func pickTheme(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let t = Theme(rawValue: raw) { ThemeStore.shared.theme = t }
    }
    @objc func toggleLogin() { LoginItem.set(!LoginItem.isOn) }
    @objc func toggleCorner() {
        BlobController.staysInCorner.toggle()
        applyCorner()
    }
    func applyCorner() {
        guard store.state.session != nil, store.state.session?.isPaused != true else { return }
        if BlobController.staysInCorner { blob.showHome() } else { blob.goHome() }
    }
    @objc func openShortcuts() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app")) }
    @objc func toggleBar() { bar.toggle() }
    @objc func toggleTuck() { BarController.tuckOn.toggle() }
    @objc func resetBar() { bar.placeRight(); bar.show() }
    @objc func quit() { NSApp.terminate(nil) }

    /// blobby://morning, blobby://night, blobby://lockin: handy for trying things from Terminal or Shortcuts.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch url.host {
            case "morning": morningNow()
            case "night": nightNow()
            case "lockin": lockIn()
            case "preview": engine.previewLooks()
            case "axdump": SidePanel.dump(to: NSHomeDirectory() + "/Library/Application Support/Blobby/axdump.txt")
            case "timeup":
                bar.ui.tab = .today
                bar.ui.previewTimeUp = true
                bar.expand()
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.bar.ui.previewTimeUp = false }
            default: break
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        loginMenuItem.state = LoginItem.isOn ? .on : .off
        cornerMenuItem.state = BlobController.staysInCorner ? .on : .off
        tuckMenuItem.state = BarController.tuckOn ? .on : .off
        for (t, i) in themeItems { i.state = ThemeStore.shared.theme == t ? .on : .off }
        // re-check in case you just made the Shortcuts
        FocusSync.checkInstalled { [weak self] ok in self?.store.focusShortcutsMissing = !ok }
    }
}

if CommandLine.arguments.contains("--bench") {
    // how long one chat check takes: word matching over 3000 characters of chat text
    let text = String(repeating: "can you explain how the cell membrane works and why it matters for transport ", count: 40).prefix(3000)
    let kw = Keywords.extract("bio 2200 exam prep"), ctx = Topics.contextWords(goal: "bio 2200 exam prep", titles: [:])
    let t = Date()
    for _ in 0..<1000 { _ = Topics.read(String(text), keywords: kw, context: ctx) }
    print(String(format: "one chat check: %.3f ms (1000 runs: %.2f s)", Date().timeIntervalSince(t), Date().timeIntervalSince(t)))
    exit(0)
}

// ./Blobby --render-icon out.png  → the app icon (the happy blob on a soft pink tile), 1024×1024
if let i = CommandLine.arguments.firstIndex(of: "--render-icon"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated {
        // tile and blob tuned together: a soft pink tile with a rosier blob so it stands out
        let colors: [Color] = [Color(hex: 0xFDEAF0), Color(hex: 0xF7CFDC)]
        Palette.iconBody = Color(hex: 0xF0AAC3)
        Palette.iconStroke = Color(hex: 0xDD80A2)
        let tile = ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                // like macOS icons: edges a touch darker, a bright glassy rim along the top
                .overlay(RoundedRectangle(cornerRadius: 185, style: .continuous).fill(
                    RadialGradient(colors: [.clear, Color(hex: 0xC85A82).opacity(0.16)], center: .init(x: 0.5, y: 0.45), startRadius: 300, endRadius: 600)))
                .overlay(RoundedRectangle(cornerRadius: 185, style: .continuous).inset(by: 3).stroke(
                    LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.25), .white.opacity(0.5)], startPoint: .top, endPoint: .bottom), lineWidth: 6))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
            // the same blob as in the app: calm face, blush, and the flower it earned
            BlobArt(mood: .calm, accessory: "🌸").frame(width: 600, height: 528).offset(y: 70)
        }
        .frame(width: 1024, height: 1024)
        NSApplication.shared.setActivationPolicy(.prohibited)   // no Dock or menu bar while drawing
        let view = NSHostingView(rootView: tile)
        view.frame = NSRect(x: 0, y: 0, width: 1024, height: 1024)
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            rep.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
    }
    exit(0)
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
